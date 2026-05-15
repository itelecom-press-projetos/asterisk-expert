"""
wallboard.py — Mini Call Center observability backend.

Subscribes to the Asterisk ARI WebSocket, listens for queue + channel events,
maintains live KPIs in Redis (5-minute rolling windows) and exposes them via
Server-Sent Events to the wallboard frontend.

Architecture:
    Asterisk ARI WS ──▶ this process ──▶ Redis (kpi:*)
                                  └────▶ SSE /events ─▶ browser
"""
from __future__ import annotations

import asyncio
import base64
import json
import logging
import os
import time
from contextlib import asynccontextmanager
from typing import AsyncIterator

import redis.asyncio as redis_async
import websockets
from fastapi import FastAPI
from fastapi.responses import StreamingResponse
from starlette.middleware.cors import CORSMiddleware

# -----------------------------------------------------------------------------
# Config (env-driven; sane defaults for docker-compose)
# -----------------------------------------------------------------------------
ARI_HOST    = os.getenv("ARI_HOST", "asterisk")
ARI_PORT    = int(os.getenv("ARI_PORT", "8088"))
ARI_APP     = os.getenv("ARI_APP",  "wallboard")
ARI_USER    = os.getenv("ARI_USER", "ariuser")
ARI_PASS    = os.getenv("ARI_PASS", "aripass")
REDIS_URL   = os.getenv("REDIS_URL", "redis://redis:6379/0")
SLA_TARGET  = int(os.getenv("SLA_TARGET_SECONDS", "20"))
WINDOW_SEC  = 300                            # 5min rolling window

log = logging.getLogger("wallboard")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

# In-memory SSE subscriber queues (one queue per HTTP client)
sse_subscribers: set[asyncio.Queue[str]] = set()


# -----------------------------------------------------------------------------
# Redis-backed KPI helpers
# -----------------------------------------------------------------------------
async def kpi_register_join(r: redis_async.Redis, queue: str, uniqueid: str) -> None:
    """Mark a caller as waiting; store enqueue timestamp for holdtime calc."""
    now = time.time()
    pipe = r.pipeline()
    pipe.hincrby("kpi:waiting", queue, 1)
    pipe.hset("call:enter", uniqueid, json.dumps({"q": queue, "t": now}))
    await pipe.execute()


async def kpi_register_connect(r: redis_async.Redis, uniqueid: str) -> None:
    """Caller answered: compute holdtime, push into sliding window."""
    raw = await r.hget("call:enter", uniqueid)
    if not raw:
        return
    entry = json.loads(raw)
    holdtime = time.time() - entry["t"]
    q = entry["q"]
    pipe = r.pipeline()
    pipe.hincrby("kpi:waiting", q, -1)
    pipe.hdel("call:enter", uniqueid)
    # ZSET by timestamp → enables 5min sliding window query
    pipe.zadd(f"kpi:answers:{q}", {f"{uniqueid}:{holdtime:.2f}": time.time()})
    pipe.zremrangebyscore(f"kpi:answers:{q}", 0, time.time() - WINDOW_SEC)
    await pipe.execute()


async def kpi_register_abandon(r: redis_async.Redis, queue: str, uniqueid: str) -> None:
    pipe = r.pipeline()
    pipe.hincrby("kpi:waiting", queue, -1)
    pipe.hdel("call:enter", uniqueid)
    pipe.zadd(f"kpi:abandons:{queue}", {uniqueid: time.time()})
    pipe.zremrangebyscore(f"kpi:abandons:{queue}", 0, time.time() - WINDOW_SEC)
    await pipe.execute()


async def kpi_snapshot(r: redis_async.Redis) -> dict:
    """Compose the current KPI view sent to the frontend."""
    queues = ["vendas", "suporte", "financeiro"]
    snap: dict = {"queues": {}, "agents": {}}
    for q in queues:
        waiting = int(await r.hget("kpi:waiting", q) or 0)
        answers = await r.zrange(f"kpi:answers:{q}", 0, -1)
        abandons = await r.zcard(f"kpi:abandons:{q}")
        total = len(answers) + abandons
        # SLA = % atendidas com holdtime <= SLA_TARGET
        under = sum(1 for a in answers if float(a.decode().split(":")[1]) <= SLA_TARGET)
        sla = (under / len(answers) * 100) if answers else None
        snap["queues"][q] = {
            "waiting": waiting,
            "answered_5m": len(answers),
            "abandoned_5m": abandons,
            "abandonment_rate": (abandons / total * 100) if total else 0,
            "sla_pct": sla,
        }
    agents = await r.hgetall("agent")
    snap["agents"] = {k.decode(): v.decode() for k, v in agents.items()}
    snap["ts"] = time.time()
    return snap


# -----------------------------------------------------------------------------
# SSE broadcast helper
# -----------------------------------------------------------------------------
async def broadcast(payload: dict) -> None:
    """Push a JSON payload to every connected SSE client."""
    msg = f"data: {json.dumps(payload)}\n\n"
    dead: list[asyncio.Queue[str]] = []
    for q in sse_subscribers:
        try:
            q.put_nowait(msg)
        except asyncio.QueueFull:
            dead.append(q)
    for q in dead:
        sse_subscribers.discard(q)


# -----------------------------------------------------------------------------
# ARI WebSocket consumer (with exponential backoff reconnect)
# -----------------------------------------------------------------------------
async def ari_consumer(r: redis_async.Redis) -> None:
    auth = base64.b64encode(f"{ARI_USER}:{ARI_PASS}".encode()).decode()
    headers = {"Authorization": f"Basic {auth}"}
    url = f"ws://{ARI_HOST}:{ARI_PORT}/ari/events?app={ARI_APP}&subscribeAll=true"
    backoff = 1.0
    while True:
        try:
            log.info("Connecting to ARI WS %s", url)
            async with websockets.connect(url, extra_headers=headers, ping_interval=20) as ws:
                backoff = 1.0
                async for raw in ws:
                    await handle_event(r, json.loads(raw))
        except Exception as exc:  # broad: reconnect on any failure
            log.warning("ARI WS error: %s — retry in %.1fs", exc, backoff)
            await broadcast({"type": "ari_disconnected"})
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, 30)


async def handle_event(r: redis_async.Redis, ev: dict) -> None:
    """Dispatch a single ARI event to KPI updates + SSE broadcast."""
    t = ev.get("type")
    if t == "QueueCallerJoin":
        await kpi_register_join(r, ev["Queue"], ev["Channel"]["id"])
    elif t == "QueueCallerLeave":
        # Could be answered (handled by Bridge events) or simple leave; ignore here
        pass
    elif t == "QueueCallerAbandon":
        await kpi_register_abandon(r, ev["Queue"], ev["Channel"]["id"])
    elif t == "BridgeCreated" or t == "ChannelEnteredBridge":
        # Heuristic: caller bridges with agent → considered "connected"
        ch = ev.get("channel") or {}
        await kpi_register_connect(r, ch.get("id", ""))
    elif t == "QueueMemberStatus":
        await r.hset("agent", ev.get("MemberName", "?"), ev.get("StateInterface", "?"))
    elif t == "ContactStatusChange":
        contact = ev.get("contact_info", {})
        await r.hset("agent", contact.get("aor", "?"), contact.get("contact_status", "?"))

    # Push the live snapshot after every relevant event
    if t in {
        "QueueCallerJoin", "QueueCallerLeave", "QueueCallerAbandon",
        "BridgeCreated", "ChannelEnteredBridge", "QueueMemberStatus",
    }:
        snap = await kpi_snapshot(r)
        await broadcast({"type": "snapshot", "data": snap})


# -----------------------------------------------------------------------------
# Periodic heartbeat — keeps SSE alive through proxies, refreshes KPIs
# -----------------------------------------------------------------------------
async def heartbeat(r: redis_async.Redis) -> None:
    while True:
        await asyncio.sleep(5)
        snap = await kpi_snapshot(r)
        await broadcast({"type": "heartbeat", "data": snap})


# -----------------------------------------------------------------------------
# FastAPI app
# -----------------------------------------------------------------------------
@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    r = redis_async.from_url(REDIS_URL)
    app.state.redis = r
    consumer_task = asyncio.create_task(ari_consumer(r))
    hb_task = asyncio.create_task(heartbeat(r))
    try:
        yield
    finally:
        consumer_task.cancel()
        hb_task.cancel()
        await r.close()


app = FastAPI(lifespan=lifespan, title="Mini Call Center Wallboard")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])


@app.get("/events")
async def sse_endpoint() -> StreamingResponse:
    q: asyncio.Queue[str] = asyncio.Queue(maxsize=128)
    sse_subscribers.add(q)

    async def event_gen() -> AsyncIterator[str]:
        try:
            # Initial snapshot
            snap = await kpi_snapshot(app.state.redis)
            yield f"data: {json.dumps({'type': 'snapshot', 'data': snap})}\n\n"
            while True:
                msg = await q.get()
                yield msg
        finally:
            sse_subscribers.discard(q)

    return StreamingResponse(event_gen(), media_type="text/event-stream")


@app.get("/healthz")
async def healthz() -> dict:
    return {"status": "ok", "subscribers": len(sse_subscribers)}


@app.get("/snapshot")
async def snapshot_endpoint() -> dict:
    return await kpi_snapshot(app.state.redis)
