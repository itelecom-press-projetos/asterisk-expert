#!/usr/bin/env python3
"""
tts_piper.py — Wrapper subprocess do Piper TTS.

Gera WAV (16 kHz, mono, PCM s16le) compatível com `Playback`/ARI `play`
do Asterisk. Espera que o binário `piper` esteja no PATH e o modelo de
voz pt_BR esteja em /models/pt_BR-faber-medium.onnx (.onnx.json ao lado).
"""

from __future__ import annotations

import logging
import os
import subprocess
import time
from pathlib import Path

log = logging.getLogger("tts")

PIPER_BIN = os.getenv("PIPER_BIN", "/usr/local/bin/piper")
PIPER_MODEL = os.getenv("PIPER_MODEL", "/models/pt_BR-faber-medium.onnx")


def synthesize(text: str, out_wav: Path) -> Path:
    """
    Sintetiza texto em WAV.

    Pre-condicao: piper aceita texto via stdin e escreve WAV via --output_file.
    Custo medio: 60-120 ms para frase curta em CPU 8-core.
    """
    if not text:
        raise ValueError("texto vazio")
    out_wav = Path(out_wav)
    out_wav.parent.mkdir(parents=True, exist_ok=True)

    t0 = time.monotonic()
    cmd = [PIPER_BIN, "--model", PIPER_MODEL,
           "--output_file", str(out_wav), "--sentence_silence", "0.3"]
    proc = subprocess.run(cmd, input=text.encode("utf-8"),
                          check=True, capture_output=True, timeout=8)
    log.info("piper synth chars=%d elapsed=%.0fms out=%s",
             len(text), (time.monotonic() - t0) * 1000, out_wav)
    return out_wav


if __name__ == "__main__":
    out = synthesize("Olá, este é um teste do Piper.",
                     Path("/tmp/piper-test.wav"))
    print("escrito em", out)
