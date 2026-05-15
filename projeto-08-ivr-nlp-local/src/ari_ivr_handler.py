#!/usr/bin/env python3
"""
ari_ivr_handler.py — Handler ARI/Stasis para IVR de NLP local.

Recebe StasisStart, grava 5s do canal, transcreve com whisper.cpp,
classifica intent com spaCy, sintetiza resposta com Piper e devolve
ao dialplan via continueInDialplan com a variável INTENT_RESULT setada.

Uso:
    python3 ari_ivr_handler.py
Variáveis de ambiente:
    ARI_URL           default: http://localhost:8088
    ARI_USER          default: ivr
    ARI_PASS          default: ivr-secret
    ARI_APP           default: ivr-handler
    RECORDING_DIR     default: /var/spool/asterisk/recording
    WHISPER_BIN       default: /usr/local/bin/whisper-cli
    WHISPER_MODEL     default: /models/ggml-small-q5_0.bin
"""

from __future__ import annotations

import asyncio
import json
import logging
import os
import subprocess
import time
from pathlib import Path

import aiohttp

from intent_classifier import classify_intent, load_nlp
from tts_piper import synthesize

log = logging.getLogger("ari-ivr")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

ARI_URL = os.getenv("ARI_URL", "http://localhost:8088")
ARI_USER = os.getenv("ARI_USER", "ivr")
ARI_PASS = os.getenv("ARI_PASS", "ivr-secret")
ARI_APP = os.getenv("ARI_APP", "ivr-handler")
REC_DIR = Path(os.getenv("RECORDING_DIR", "/var/spool/asterisk/recording"))
WHISPER_BIN = os.getenv("WHISPER_BIN", "/usr/local/bin/whisper-cli")
WHISPER_MODEL = os.getenv("WHISPER_MODEL", "/models/ggml-small-q5_0.bin")
PROMPT_INICIAL = "sounds/custom/saudacao-ivr"   # WAV pre-renderizado

REC_DIR.mkdir(parents=True, exist_ok=True)


async def ari_post(session: aiohttp.ClientSession, path: str, **params):
    url = f"{ARI_URL}/ari{path}"
    async with session.post(url, params=params,
                            auth=aiohttp.BasicAuth(ARI_USER, ARI_PASS)) as resp:
        resp.raise_for_status()
        if resp.content_type == "application/json":
            return await resp.json()
        return None


async def transcribe(wav_path: Path) -> str:
    """Chama whisper.cpp via subprocess. Roda em executor para nao bloquear."""
    loop = asyncio.get_running_loop()
    def _run() -> str:
        t0 = time.monotonic()
        cmd = [WHISPER_BIN, "-m", WHISPER_MODEL, "-l", "pt",
               "-t", "8", "-of", str(wav_path.with_suffix("")),
               "-otxt", "-nt", str(wav_path)]
        subprocess.run(cmd, check=True, capture_output=True, timeout=10)
        txt = wav_path.with_suffix(".txt").read_text(encoding="utf-8").strip()
        log.info("whisper transcript=%r elapsed=%.0fms",
                 txt, (time.monotonic() - t0) * 1000)
        return txt
    return await loop.run_in_executor(None, _run)


async def handle_stasis_start(session: aiohttp.ClientSession, event: dict, nlp) -> None:
    channel_id = event["channel"]["id"]
    uniqueid = event["channel"]["caller"]["number"] + "-" + channel_id
    log.info("StasisStart channel=%s caller=%s", channel_id,
             event["channel"]["caller"]["number"])

    # 1. Answer + saudacao pre-renderizada
    await ari_post(session, f"/channels/{channel_id}/answer")
    await ari_post(session, f"/channels/{channel_id}/play",
                   media=f"sound:{PROMPT_INICIAL}")
    await asyncio.sleep(2.0)   # espera fim do prompt

    # 2. Record 5s
    rec_name = f"rec-{uniqueid}"
    await ari_post(session, f"/channels/{channel_id}/record",
                   name=rec_name, format="wav", maxDurationSeconds=5,
                   maxSilenceSeconds=1, beep="true")
    await asyncio.sleep(5.5)   # +VAD margin

    # 3. Transcribe + classify
    wav_path = REC_DIR / f"{rec_name}.wav"
    if not wav_path.exists():
        log.warning("recording not found: %s", wav_path)
        await ari_post(session, f"/channels/{channel_id}/continue",
                       context="ivr-nlp", extension="fallback", priority="1")
        return

    transcript = await transcribe(wav_path)
    intent, slots = classify_intent(nlp, transcript)
    log.info("intent=%s slots=%s", intent, slots)

    # 4. TTS de confirmacao + playback
    resposta = {
        "saldo": "Consultando seu saldo agora.",
        "segunda_via": "Vou gerar a segunda via da sua fatura.",
        "atendente": "Transferindo para um atendente.",
        "encerrar": "Obrigado pelo contato. Até logo.",
        "fallback": "Desculpe, não entendi. Vou transferir para um atendente.",
    }.get(intent, "Processando.")
    tts_wav = REC_DIR / f"tts-{uniqueid}.wav"
    synthesize(resposta, tts_wav)
    media_uri = f"sound:{tts_wav.with_suffix('')}"
    await ari_post(session, f"/channels/{channel_id}/play", media=media_uri)
    await asyncio.sleep(2.5)

    # 5. Volta para o dialplan com INTENT_RESULT
    await ari_post(session, f"/channels/{channel_id}/variable",
                   variable="INTENT_RESULT", value=intent)
    await ari_post(session, f"/channels/{channel_id}/continue",
                   context="ivr-nlp", extension=intent, priority="1")

    # 6. Limpeza
    for p in (wav_path, wav_path.with_suffix(".txt"), tts_wav):
        p.unlink(missing_ok=True)


async def main() -> None:
    log.info("loading spaCy pt_core_news_sm...")
    nlp = load_nlp()
    log.info("connecting to ARI %s as app=%s", ARI_URL, ARI_APP)

    ws_url = f"{ARI_URL.replace('http', 'ws')}/ari/events?app={ARI_APP}"
    auth = aiohttp.BasicAuth(ARI_USER, ARI_PASS)

    async with aiohttp.ClientSession(auth=auth) as session:
        async with session.ws_connect(ws_url) as ws:
            log.info("WS connected; waiting for StasisStart")
            async for msg in ws:
                if msg.type != aiohttp.WSMsgType.TEXT:
                    continue
                event = json.loads(msg.data)
                if event.get("type") == "StasisStart":
                    asyncio.create_task(handle_stasis_start(session, event, nlp))


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        log.info("shutdown requested")
