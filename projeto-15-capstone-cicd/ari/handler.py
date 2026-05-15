"""
handler.py - Capstone ARI Bridge

Bridge FastAPI que:
  1. mantem conexao WebSocket com res_ari do Asterisk consumindo o
     Stasis app "capstone-app",
  2. expoe endpoint REST POST /capstone/playback/{channelId} para
     acionamento sob demanda,
  3. publica metricas Prometheus em /metrics.

Decisao de design: NAO patcheamos o res_ari_*.so do Asterisk para
adicionar nossa rota. Em vez disso esta bridge fica como proxy/sidecar.
Veja capitulo 40 do livro "Asterisk 22 Especialista" (iTelecom Press)
para o trade-off completo.

Roda em: python3 -m uvicorn handler:app --host 0.0.0.0 --port 8000
"""
import asyncio
import logging
import os
from collections import defaultdict
from typing import Optional

import aioari
import httpx
from fastapi import FastAPI, HTTPException
from prometheus_client import Counter, Histogram, make_asgi_app
from pydantic import BaseModel

ARI_URL  = os.environ.get("ARI_URL", "http://asterisk:8088")
ARI_USER = os.environ.get("ARI_USER", "capstone")
ARI_PASS = os.environ.get("ARI_PASS", "changeme")
APP_NAME = os.environ.get("STASIS_APP", "capstone-app")

logging.basicConfig(level=logging.INFO,
                    format="%(asctime)s [%(levelname)s] %(message)s")
log = logging.getLogger("capstone-handler")

# ---------------------------------------------------------------------------
# Estado in-memory: ultimo disposition por caller. Em producao, usar Redis
# com TTL para sobreviver a restart e escalar horizontalmente.
# ---------------------------------------------------------------------------
last_disposition: dict[str, str] = defaultdict(lambda: "")

# ---------------------------------------------------------------------------
# Metricas Prometheus expostas em /metrics
# ---------------------------------------------------------------------------
playback_total = Counter("capstone_playback_total",
                         "Total de playbacks acionados via bridge",
                         ["decision"])
playback_latency = Histogram("capstone_playback_seconds",
                             "Latencia do POST playback (s)",
                             buckets=(0.01, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5))

app = FastAPI(title="Capstone ARI Bridge", version="1.0.0")
app.mount("/metrics", make_asgi_app())

# ---------------------------------------------------------------------------
# Cliente ARI global - reusa conexao entre requests
# ---------------------------------------------------------------------------
ari_client: Optional[aioari.Client] = None


class PlaybackRequest(BaseModel):
    defaultPrompt: str
    fallbackPrompt: Optional[str] = None


def decide(channel_id: str, body: PlaybackRequest) -> tuple[str, str]:
    """Decide entre default e fallback com base em last_disposition[channel]."""
    prev = last_disposition.get(channel_id, "")
    if body.fallbackPrompt and prev in ("BUSY", "CONGESTION"):
        return body.fallbackPrompt, f"last-call-{prev.lower()}"
    return body.defaultPrompt, "default"


@app.get("/healthz")
async def healthz():
    return {"status": "ok", "ari_connected": ari_client is not None}


@app.post("/capstone/playback/{channel_id}")
@playback_latency.time()
async def playback(channel_id: str, body: PlaybackRequest):
    if ari_client is None:
        raise HTTPException(503, "Asterisk ARI indisponivel")

    chosen, reason = decide(channel_id, body)
    try:
        chan = await ari_client.channels.get(channelId=channel_id)
        await chan.play(media=f"sound:{chosen}")
    except httpx.HTTPStatusError as e:
        if e.response.status_code == 404:
            raise HTTPException(404, f"Canal {channel_id} nao encontrado")
        raise HTTPException(503, str(e))

    playback_total.labels(decision=reason).inc()
    log.info("playback decided=%s reason=%s channel=%s",
             chosen, reason, channel_id)
    return {"channelId": channel_id, "decided": chosen, "reason": reason}


async def on_stasis_start(_objs, event):
    """Captura StasisStart - aqui poderiamos armar lógica de URA."""
    chan = event.get("channel", {})
    log.info("StasisStart channel=%s caller=%s",
             chan.get("id"), chan.get("caller", {}).get("number"))


async def on_channel_destroyed(_objs, event):
    """Atualiza cache de disposition para informar proximas decisoes."""
    chan = event.get("channel", {})
    chan_id = chan.get("id", "")
    disp = event.get("cause_txt", "")
    if chan_id:
        last_disposition[chan_id] = disp
        log.debug("cache disposition channel=%s disp=%s", chan_id, disp)


async def ari_loop():
    global ari_client
    while True:
        try:
            log.info("conectando ao ARI em %s", ARI_URL)
            ari_client = await aioari.connect(ARI_URL, ARI_USER, ARI_PASS)
            ari_client.on_channel_event("StasisStart", on_stasis_start)
            ari_client.on_channel_event("ChannelDestroyed",
                                        on_channel_destroyed)
            await ari_client.run(apps=APP_NAME)
        except Exception as e:
            log.error("ARI loop morreu: %s - reconnect em 5s", e)
            ari_client = None
            await asyncio.sleep(5)


@app.on_event("startup")
async def startup():
    asyncio.create_task(ari_loop())
