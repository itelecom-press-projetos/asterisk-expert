"""orchestrator/main.py — Encadeia STT → LLM → TTS para o app_ai_ivr.

Protocolo AudioSocket (compat. res_audiosocket do Asterisk 22):
  Frame: 1 byte KIND + 2 bytes LENGTH (big-endian) + payload
  KIND_ID     0x01  payload = JSON com session/prompt/model/voice
  KIND_SLIN   0x10  payload = PCM 16-bit 16 kHz mono (slin16)
  KIND_HANGUP 0x00  fim de sessão
  KIND_ERROR  0xFF  erro

iTelecom Press — Asterisk Expert (cap. 27)
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import struct
import time
from collections import deque

from anthropic import AsyncAnthropic
from faster_whisper import WhisperModel
from TTS.api import TTS

# === Constantes do protocolo =================================================
KIND_HANGUP, KIND_ID, KIND_SLIN, KIND_ERROR = 0x00, 0x01, 0x10, 0xFF
SAMPLE_RATE = 16_000              # slin16
FRAME_MS = 20
FRAME_BYTES = SAMPLE_RATE * 2 * FRAME_MS // 1000  # 640 bytes / 20ms
SILENCE_END_MS = 700              # silêncio que encerra fala (VAD)
LISTEN_PORT = int(os.getenv("LISTEN_PORT", "9092"))

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("ai_ivr")

# === Modelos carregados na inicialização (warm) ==============================
WHISPER_MODEL = os.getenv("WHISPER_MODEL", "large-v3")
TTS_MODEL = os.getenv("TTS_MODEL", "tts_models/multilingual/multi-dataset/xtts_v2")
DEVICE = os.getenv("DEVICE", "cuda")  # "cpu" para fallback sem GPU

log.info("carregando whisper=%s device=%s", WHISPER_MODEL, DEVICE)
whisper = WhisperModel(WHISPER_MODEL, device=DEVICE,
                       compute_type="float16" if DEVICE == "cuda" else "int8")
log.info("carregando xtts=%s", TTS_MODEL)
xtts = TTS(TTS_MODEL).to(DEVICE)
claude = AsyncAnthropic()

# === System prompt (cacheable) ==============================================
SYSTEM_PROMPT = """Você é um atendente virtual de telefonia. Responda em PT-BR,
no máximo 2 frases curtas. Se o usuário pedir transferência humana, retorne
intent="transferir". Se pedir agendamento, intent="agendar". Se pedir saldo
ou consulta de fatura, intent="saldo". Não invente informações."""

TOOLS = [
    {"name": "transferir", "description": "Transferir para humano",
     "input_schema": {"type": "object", "properties": {"motivo": {"type": "string"}}}},
    {"name": "agendar", "description": "Agendar consulta",
     "input_schema": {"type": "object", "properties": {"data": {"type": "string"}}}},
    {"name": "saldo", "description": "Consultar saldo da conta",
     "input_schema": {"type": "object", "properties": {}}},
]


# === Helpers de frame ========================================================
async def read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes]:
    hdr = await reader.readexactly(3)
    kind = hdr[0]
    length = struct.unpack(">H", hdr[1:])[0]
    payload = await reader.readexactly(length) if length else b""
    return kind, payload


def write_frame(writer: asyncio.StreamWriter, kind: int, payload: bytes) -> None:
    writer.write(bytes([kind]) + struct.pack(">H", len(payload)) + payload)


# === VAD simples por energia (substituir por silero em prod) ================
def is_silence(pcm: bytes, threshold: int = 500) -> bool:
    """Heurística rápida: amplitude RMS abaixo de threshold = silêncio."""
    if not pcm:
        return True
    samples = struct.unpack(f"<{len(pcm)//2}h", pcm)
    rms = (sum(s * s for s in samples) / len(samples)) ** 0.5
    return rms < threshold


# === Pipeline STT → LLM → TTS ===============================================
async def transcribe(pcm: bytes) -> str:
    """Whisper STT — converte buffer PCM para texto PT-BR."""
    import numpy as np
    audio = np.frombuffer(pcm, dtype=np.int16).astype("float32") / 32768.0
    segments, _ = whisper.transcribe(audio, language="pt", beam_size=1)
    return " ".join(s.text.strip() for s in segments)


async def llm_turn(history: list[dict], user_text: str) -> tuple[str, str | None]:
    """Claude turn: retorna (texto_resposta, intent_ou_None)."""
    history.append({"role": "user", "content": user_text})
    resp = await claude.messages.create(
        model="claude-sonnet-4-5",
        max_tokens=512,
        temperature=0.3,
        system=[{"type": "text", "text": SYSTEM_PROMPT,
                 "cache_control": {"type": "ephemeral"}}],
        tools=TOOLS,
        messages=history,
    )
    text_parts, intent = [], None
    for block in resp.content:
        if block.type == "text":
            text_parts.append(block.text)
        elif block.type == "tool_use":
            intent = block.name
    return " ".join(text_parts), intent


async def synthesize_stream(text: str):
    """Coqui XTTS — gera PCM em chunks de 640 bytes (20ms)."""
    import numpy as np
    wav = xtts.tts(text=text, language="pt", speaker_wav=None)
    pcm = (np.array(wav) * 32767).astype("<i2").tobytes()
    for i in range(0, len(pcm), FRAME_BYTES):
        yield pcm[i:i + FRAME_BYTES]


# === Sessão por conexão TCP ==================================================
async def handle_session(reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
    addr = writer.get_extra_info("peername")
    session_id = "?"
    history: list[dict] = []
    audio_buf = bytearray()
    silence_ms = 0
    turns = 0
    log.info("nova sessão de %s", addr)

    try:
        while True:
            kind, payload = await read_frame(reader)
            if kind == KIND_HANGUP:
                log.info("[%s] HANGUP após %d turnos", session_id, turns)
                break

            if kind == KIND_ID:
                meta = json.loads(payload.decode("utf-8", errors="replace"))
                session_id = meta.get("session", "?")[:8]
                log.info("[%s] sessão iniciada prompt=%s", session_id, meta.get("prompt"))
                continue

            if kind != KIND_SLIN:
                continue

            audio_buf.extend(payload)
            silence_ms = silence_ms + FRAME_MS if is_silence(payload) else 0

            if silence_ms >= SILENCE_END_MS and len(audio_buf) > FRAME_BYTES * 5:
                t0 = time.monotonic()
                user_text = await transcribe(bytes(audio_buf))
                t_stt = (time.monotonic() - t0) * 1000

                if not user_text.strip():
                    audio_buf.clear(); silence_ms = 0; continue

                t1 = time.monotonic()
                reply, intent = await llm_turn(history, user_text)
                t_llm = (time.monotonic() - t1) * 1000

                history.append({"role": "assistant", "content": reply})
                turns += 1
                log.info("[%s] turno=%d stt=%.0fms llm=%.0fms intent=%s",
                         session_id, turns, t_stt, t_llm, intent)

                async for chunk in synthesize_stream(reply):
                    write_frame(writer, KIND_SLIN, chunk)
                    await writer.drain()

                audio_buf.clear()
                silence_ms = 0

                if intent:
                    log.info("[%s] intent=%s, encerrando para dialplan", session_id, intent)
                    break

    except asyncio.IncompleteReadError:
        log.info("[%s] conexão encerrada pelo Asterisk", session_id)
    except Exception as exc:  # noqa: BLE001
        log.exception("[%s] erro: %s", session_id, exc)
    finally:
        writer.close()
        await writer.wait_closed()


async def main() -> None:
    server = await asyncio.start_server(handle_session, "0.0.0.0", LISTEN_PORT)
    log.info("orchestrator escutando em :%d", LISTEN_PORT)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
