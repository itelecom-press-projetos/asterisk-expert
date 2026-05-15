#!/usr/bin/env bash
# run.sh — executa SIPp a 5.000 CPS por 60 segundos contra o nó alvo.
#
# Saídas (no diretório atual):
#   highload_<timestamp>_messages.log
#   highload_<timestamp>_errors.log
#   highload_<timestamp>_stat.csv      (latências p50/p95/p99)
#   highload_<timestamp>_retrans.csv   (retransmissões)
set -euo pipefail

TARGET="${1:-127.0.0.1:5060}"
RATE="${RATE:-5000}"        # CPS
DURATION="${DURATION:-60}"   # segundos
MAX_CONC="${MAX_CONC:-50000}"

SCRIPT="$(dirname "$0")/sipp-5kcps.xml"
STAMP=$(date +%Y%m%d_%H%M%S)
PREFIX="highload_${STAMP}"

echo "[bench] target=$TARGET rate=${RATE}cps duration=${DURATION}s"
echo "[bench] prefix=$PREFIX"

# -r RATE           taxa de chegada CPS
# -rp 1000ms        janela de aplicação da taxa (1s)
# -d 1000           cada chamada dura 1s (acordo com Wait do dialplan)
# -l MAX_CONC       teto de chamadas simultâneas (proteção)
# -m TOTAL          encerra após TOTAL chamadas (RATE * DURATION)
# -trace_*          gera CSVs de diagnóstico
TOTAL=$((RATE * DURATION))

sipp -sf "$SCRIPT" \
     -r "$RATE" -rp 1000ms \
     -d 1000 \
     -l "$MAX_CONC" \
     -m "$TOTAL" \
     -trace_err -trace_stat -trace_rtt -trace_retrans \
     -stf "${PREFIX}_stat.csv" \
     -error_file "${PREFIX}_errors.log" \
     -message_file "${PREFIX}_messages.log" \
     "$TARGET"

echo
echo "[bench] concluído. Parse com:"
echo "  python3 parse-results.py ${PREFIX}_stat.csv ${PREFIX}_errors.log"
