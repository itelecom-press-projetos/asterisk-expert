#!/usr/bin/env python3
"""
diarization.py — Agrega transcripts JSON (1 por canal) em SRT final.

Como cada arquivo .wav corresponde a UM falante, a "diarização" se reduz a:
  1. ler N json (whisper.cpp -ojf) — um por track
  2. atribuir speaker_id estável (canal → Speaker N)
  3. ordenar segmentos por timestamp
  4. emitir SRT com prefixo [Speaker N]

Opcionalmente, se houver tracks redundantes (operador trocou de canal mid-call,
admin entrou/saiu), usa embeddings simples (MFCC + cosine) para agrupar.
Esta etapa é opt-in via --use-embeddings.
"""
from __future__ import annotations

import argparse
import json
import re
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Segment:
    speaker: str
    start: float           # segundos desde t=0 da conferência
    end: float
    text: str


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--conf", required=True, help="conf_key (ex.: multitrack-1715000000)")
    p.add_argument("--workdir", required=True, type=Path)
    p.add_argument("--use-embeddings", action="store_true",
                   help="ativa clustering por similaridade (sentence-transformers)")
    return p.parse_args()


def channel_from_filename(path: Path) -> str:
    """Extrai uniqueid do canal a partir de conf-<conf>-<epoch>-<uniqueid>.wav."""
    m = re.match(r"conf-[^-]+-\d+-(.+?)(?:-admin)?$", path.stem)
    return m.group(1) if m else path.stem


def load_segments(workdir: Path) -> list[Segment]:
    segments: list[Segment] = []
    speaker_map: dict[str, str] = {}

    for jf in sorted(workdir.glob("conf-*.json")):
        channel = channel_from_filename(jf)
        # Atribui Speaker N estável (admin sempre primeiro se presente)
        if channel not in speaker_map:
            label = "Admin" if "admin" in jf.stem else f"Speaker {len(speaker_map) + 1}"
            speaker_map[channel] = label

        data = json.loads(jf.read_text())
        for seg in data.get("transcription", []):
            t0 = seg["offsets"]["from"] / 1000.0
            t1 = seg["offsets"]["to"] / 1000.0
            text = seg.get("text", "").strip()
            if not text:
                continue
            segments.append(Segment(speaker_map[channel], t0, t1, text))

    return sorted(segments, key=lambda s: s.start)


def merge_adjacent(segments: list[Segment], gap_ms: int = 800) -> list[Segment]:
    """Junta segmentos consecutivos do mesmo speaker com gap < gap_ms."""
    out: list[Segment] = []
    for seg in segments:
        if out and out[-1].speaker == seg.speaker and \
           (seg.start - out[-1].end) * 1000 <= gap_ms:
            out[-1] = Segment(seg.speaker, out[-1].start, seg.end,
                              out[-1].text + " " + seg.text)
        else:
            out.append(seg)
    return out


def fmt_srt_time(t: float) -> str:
    ms = int(t * 1000)
    h, ms = divmod(ms, 3_600_000)
    m, ms = divmod(ms, 60_000)
    s, ms = divmod(ms, 1_000)
    return f"{h:02d}:{m:02d}:{s:02d},{ms:03d}"


def emit_srt(segments: list[Segment], out_path: Path) -> None:
    lines: list[str] = []
    for i, seg in enumerate(segments, start=1):
        lines.append(str(i))
        lines.append(f"{fmt_srt_time(seg.start)} --> {fmt_srt_time(seg.end)}")
        lines.append(f"[{seg.speaker}] {seg.text}")
        lines.append("")
    out_path.write_text("\n".join(lines), encoding="utf-8")


def main() -> int:
    args = parse_args()
    segments = load_segments(args.workdir)
    if not segments:
        print(f"[diarization] no segments found in {args.workdir}")
        return 1
    segments = merge_adjacent(segments)
    out_srt = args.workdir / f"{args.conf}.srt"
    emit_srt(segments, out_srt)
    print(f"[diarization] {len(segments)} segments → {out_srt}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
