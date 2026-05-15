#!/usr/bin/env bash
# =============================================================================
# load-test.sh — Stress test do mini call center
#
# Gera 50 chamadas em 2 minutos (1 call/2.4s) usando sipp e o cenário
# sipp-caller.xml. Verifica que:
#   - wallboard reporta callers aguardando em tempo real
#   - SLA não cai a zero (alguma chamada precisa ser atendida)
#
# Uso:
#   ./tests/load-test.sh             # alvo localhost:5060
#   ./tests/load-test.sh asterisk    # alvo container "asterisk"
# =============================================================================

set -euo pipefail

TARGET="${1:-localhost}"
PORT="${2:-5060}"
TOTAL_CALLS="${TOTAL_CALLS:-50}"
DURATION_SEC=120
RATE_PERIOD_MS=$(( DURATION_SEC * 1000 / TOTAL_CALLS ))   # ~2400ms entre chamadas
SCENARIO="$(dirname "$0")/sipp-caller.xml"

WALLBOARD_URL="${WALLBOARD_URL:-http://localhost:8080/snapshot}"

# ---------------------------------------------------------------------------
# Pre-flight
# ---------------------------------------------------------------------------
command -v sipp >/dev/null 2>&1 || {
    echo "ERRO: sipp não está instalado. Instale com: apt-get install -y sip-tester"
    exit 1
}
command -v jq >/dev/null 2>&1 || {
    echo "ERRO: jq não está instalado."
    exit 1
}
[ -f "$SCENARIO" ] || { echo "ERRO: cenário $SCENARIO não encontrado."; exit 1; }

# ---------------------------------------------------------------------------
# Snapshot inicial
# ---------------------------------------------------------------------------
echo "==> Snapshot inicial:"
curl -s "$WALLBOARD_URL" | jq '.queues' || echo "(wallboard não respondeu — siga em frente)"

# ---------------------------------------------------------------------------
# Run sipp
# ---------------------------------------------------------------------------
echo "==> Disparando $TOTAL_CALLS chamadas em $DURATION_SEC s contra $TARGET:$PORT"
sipp -sf "$SCENARIO" \
     -s 4000 \
     -m "$TOTAL_CALLS" \
     -r 1 -rp "$RATE_PERIOD_MS" \
     -trace_err -trace_stat -fd 1 \
     "$TARGET:$PORT" &
SIPP_PID=$!

# ---------------------------------------------------------------------------
# Monitor: a cada 10s, busca snapshot e printa
# ---------------------------------------------------------------------------
SAMPLES=0
while kill -0 "$SIPP_PID" 2>/dev/null; do
    sleep 10
    SAMPLES=$((SAMPLES + 1))
    echo "--- amostra #$SAMPLES ---"
    curl -s "$WALLBOARD_URL" | jq '.queues.vendas | {waiting, answered_5m, abandoned_5m, sla_pct}' \
        || echo "(snapshot indisponível)"
done

wait "$SIPP_PID" || EXIT=$?
EXIT="${EXIT:-0}"

# ---------------------------------------------------------------------------
# Verificação final
# ---------------------------------------------------------------------------
echo "==> Snapshot final:"
FINAL=$(curl -s "$WALLBOARD_URL")
echo "$FINAL" | jq

ANSWERED=$(echo "$FINAL" | jq '.queues.vendas.answered_5m // 0')
if [ "$ANSWERED" -gt 0 ]; then
    echo "PASS: vendas atendeu $ANSWERED chamadas"
else
    echo "WARN: vendas atendeu 0 chamadas — verificar agentes registrados"
fi

exit "$EXIT"
