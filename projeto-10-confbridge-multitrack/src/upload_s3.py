#!/usr/bin/env python3
"""
upload_s3.py — Wrapper sobre `aws s3 cp` para subir tracks + SRT + manifest.

Faz três coisas e nada mais:
  1. Sobe o diretório da conferência para s3://{bucket}/{conf_key}/
  2. Tagueia objetos com `retention=90d` (consumido pela lifecycle rule)
  3. Cria/atualiza um manifest.json com metadados da conferência

Lifecycle (criado uma vez via terraform/console, não aqui):
    Filter: tag retention=90d
    Transition 30d → STANDARD_IA
    Expiration 90d
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--bucket", required=True)
    p.add_argument("--conf", required=True, help="conf_key")
    p.add_argument("--dir", required=True, type=Path)
    p.add_argument("--endpoint", help="endpoint custom (MinIO)")
    p.add_argument("--sse", default="AES256", help="SSE algorithm (AES256/aws:kms)")
    return p.parse_args()


def aws_cmd(endpoint: str | None) -> list[str]:
    cmd = ["aws"]
    if endpoint:
        cmd += ["--endpoint-url", endpoint]
    return cmd


def write_manifest(conf: str, workdir: Path) -> Path:
    manifest = {
        "conf_key": conf,
        "uploaded_at": datetime.now(timezone.utc).isoformat(),
        "tracks": sorted(p.name for p in workdir.glob("conf-*.wav")),
        "transcripts": sorted(p.name for p in workdir.glob("conf-*.json")),
        "srt": f"{conf}.srt",
        "mixdown": "mixdown.wav",
        "retention_days": 90,
        "sse": "AES256",
    }
    out = workdir / "manifest.json"
    out.write_text(json.dumps(manifest, indent=2))
    return out


def main() -> int:
    args = parse_args()
    if not args.dir.is_dir():
        print(f"[upload_s3] not a directory: {args.dir}", file=sys.stderr)
        return 1

    write_manifest(args.conf, args.dir)

    prefix = f"s3://{args.bucket}/{args.conf}/"
    base = aws_cmd(args.endpoint)
    cmd = base + [
        "s3", "cp", str(args.dir), prefix,
        "--recursive",
        "--sse", args.sse,
        "--metadata", "retention=90d",
    ]
    print(f"[upload_s3] {' '.join(cmd)}")
    rc = subprocess.call(cmd)
    if rc != 0:
        print(f"[upload_s3] FAILED rc={rc}", file=sys.stderr)
        return rc

    # Tag explícita para lifecycle rule (metadata sozinho não dispara)
    list_cmd = base + ["s3", "ls", prefix, "--recursive"]
    out = subprocess.check_output(list_cmd).decode()
    for line in out.splitlines():
        key = line.split()[-1]
        subprocess.call(base + [
            "s3api", "put-object-tagging",
            "--bucket", args.bucket,
            "--key", key,
            "--tagging", "TagSet=[{Key=retention,Value=90d}]",
        ])
    print(f"[upload_s3] tagged {len(out.splitlines())} objects retention=90d")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
