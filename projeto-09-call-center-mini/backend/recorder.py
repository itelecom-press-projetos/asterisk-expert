"""
recorder.py — Index Asterisk MixMonitor recordings into Postgres.

Listens to CEL APP_START events fired by Asterisk when MixMonitor begins
recording. Extracts the channel/agent/skill metadata and writes a row to
the `recordings` table for later querying / retention / compliance.

The actual audio file lives on disk (MixMonitor writes WAV directly). This
indexer only adds the metadata layer needed by the UI and audit queries.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import re
from datetime import datetime

import asyncpg
from panoramisk import Manager        # pure-asyncio AMI client

# -----------------------------------------------------------------------------
# Config
# -----------------------------------------------------------------------------
AMI_HOST = os.getenv("AMI_HOST", "asterisk")
AMI_PORT = int(os.getenv("AMI_PORT", "5038"))
AMI_USER = os.getenv("AMI_USER", "recorder")
AMI_PASS = os.getenv("AMI_PASS", "recpass")
PG_DSN   = os.getenv("PG_DSN",   "postgresql://callcenter:cc@postgres:5432/callcenter")

log = logging.getLogger("recorder")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

# MixMonitor app data format we configured in extensions.conf:
# "/var/spool/asterisk/recordings/<uniqueid>-<skill>.wav,b,/usr/local/bin/upload-s3.sh <file> <skill>"
APPDATA_RE = re.compile(
    r"(?P<path>[^,]+\.wav).*?(?P<file>[A-Za-z0-9.-]+)\s+(?P<skill>vendas|suporte|financeiro)"
)


# -----------------------------------------------------------------------------
# DB helper
# -----------------------------------------------------------------------------
async def insert_recording(pool: asyncpg.Pool, row: dict) -> None:
    sql = """
        INSERT INTO recordings (uniqueid, linkedid, agent, skill, started_at, path, tenant)
        VALUES ($1, $2, $3, $4, $5, $6, $7)
        ON CONFLICT (uniqueid) DO NOTHING
    """
    async with pool.acquire() as conn:
        await conn.execute(
            sql,
            row["uniqueid"], row["linkedid"], row["agent"], row["skill"],
            row["started_at"], row["path"], row["tenant"],
        )
    log.info("recording indexed: %(uniqueid)s skill=%(skill)s agent=%(agent)s", row)


# -----------------------------------------------------------------------------
# CEL event handler — fires for every channel event Asterisk reports via AMI
# -----------------------------------------------------------------------------
async def on_cel(manager: Manager, message, pool: asyncpg.Pool) -> None:
    if message.get("EventName") != "APP_START":
        return
    if message.get("Application") != "MixMonitor":
        return

    appdata = message.get("AppData", "")
    m = APPDATA_RE.search(appdata)
    if not m:
        log.debug("MixMonitor APP_START but appdata format unexpected: %s", appdata)
        return

    row = {
        "uniqueid": message.get("UniqueID", ""),
        "linkedid": message.get("LinkedID", ""),
        "agent":    message.get("CallerIDname") or message.get("Channel", "?"),
        "skill":    m.group("skill"),
        "started_at": datetime.utcnow(),
        "path":     m.group("path"),
        "tenant":   "default",
    }
    await insert_recording(pool, row)


# -----------------------------------------------------------------------------
# Hangup correlation — fill duration column when call ends
# -----------------------------------------------------------------------------
async def on_hangup(pool: asyncpg.Pool, message) -> None:
    if message.get("EventName") != "HANGUP":
        return
    uniqueid = message.get("UniqueID")
    if not uniqueid:
        return
    sql = """
        UPDATE recordings
           SET ended_at = now(),
               duration_seconds = EXTRACT(EPOCH FROM (now() - started_at))::int
         WHERE uniqueid = $1 AND ended_at IS NULL
    """
    async with pool.acquire() as conn:
        await conn.execute(sql, uniqueid)


# -----------------------------------------------------------------------------
# Bootstrap with reconnect loop
# -----------------------------------------------------------------------------
async def main() -> None:
    pool = await asyncpg.create_pool(PG_DSN, min_size=1, max_size=5)
    backoff = 1.0
    while True:
        try:
            log.info("Connecting to AMI %s:%d", AMI_HOST, AMI_PORT)
            manager = Manager(host=AMI_HOST, port=AMI_PORT, username=AMI_USER, secret=AMI_PASS)
            await manager.connect()
            backoff = 1.0

            manager.register_event("CEL",   lambda m: asyncio.create_task(on_cel(manager, m, pool)))
            manager.register_event("Hangup", lambda m: asyncio.create_task(on_hangup(pool, m)))

            # Block until disconnected
            while manager.connected:
                await asyncio.sleep(5)
        except Exception as exc:
            log.warning("AMI error: %s — retry in %.1fs", exc, backoff)
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, 30)


if __name__ == "__main__":
    asyncio.run(main())
