#!/usr/bin/env bash
# tests/smoke.sh — valida que o módulo cdr_kafka entrega CDR ao topic.
#
# Pré-requisito: `docker compose up -d` rodando + `make` executado
# na raiz do projeto. Requer `kcat` e `jq` no host (ou via container).

set -euo pipefail

TOPIC="${TOPIC:-asterisk.cdrs}"
BROKER="${BROKER:-localhost:9092}"
SIPP_BIN="${SIPP_BIN:-sipp}"
ASTERISK_HOST="${ASTERISK_HOST:-localhost}"

KCAT() { docker compose exec -T kcat kcat -b kafka:9092 "$@"; }

step() { printf "\n\033[1;34m▸ %s\033[0m\n" "$*"; }
fail() { printf "\n\033[1;31m✗ FAIL: %s\033[0m\n" "$*" >&2; exit 1; }
ok()   { printf "\033[1;32m✓ %s\033[0m\n" "$*"; }

# ─────────────────────────────────────────────────────────────────
step "1/5 — verificar módulo carregado no Asterisk"
docker compose exec -T asterisk asterisk -rx "module load cdr_kafka.so" >/dev/null 2>&1 || true
docker compose exec -T asterisk asterisk -rx "core show cdr backends" \
    | grep -q cdr_kafka || fail "cdr_kafka não registrado"
ok "módulo registrado"

# ─────────────────────────────────────────────────────────────────
step "2/5 — snapshot do offset atual"
START_OFFSET=$(KCAT -t "$TOPIC" -L -J 2>/dev/null \
    | jq -r '.topics[0].partitions[0].high // "0"')
echo "  offset inicial: $START_OFFSET"

# ─────────────────────────────────────────────────────────────────
step "3/5 — disparar chamada SIPp (UAC -> Asterisk -> bye)"
if command -v "$SIPP_BIN" >/dev/null 2>&1; then
    "$SIPP_BIN" -sf tests/load.sipp -s 9999 -m 1 -l 1 \
        -trace_err "$ASTERISK_HOST" >/dev/null 2>&1 \
        || fail "SIPp falhou"
else
    # fallback: originate direto via CLI
    docker compose exec -T asterisk asterisk -rx \
        "channel originate Local/9999@smoke application Wait 2" >/dev/null
fi
ok "chamada disparada"

sleep 3  # CDR fecha após hangup; dá tempo do producer enviar

# ─────────────────────────────────────────────────────────────────
step "4/5 — validar offset cresceu"
NEW_OFFSET=$(KCAT -t "$TOPIC" -L -J 2>/dev/null \
    | jq -r '.topics[0].partitions[0].high // "0"')
echo "  offset final: $NEW_OFFSET"

if [ "$NEW_OFFSET" -le "$START_OFFSET" ]; then
    docker compose exec -T asterisk asterisk -rx "cdr kafka stats" || true
    fail "nenhum CDR publicado"
fi
ok "$(( NEW_OFFSET - START_OFFSET )) CDR(s) publicado(s)"

# ─────────────────────────────────────────────────────────────────
step "5/5 — validar schema JSON da última mensagem"
LAST=$(KCAT -t "$TOPIC" -C -o -1 -e -q 2>/dev/null)
echo "$LAST" | jq -e '.uniqueid and .src and .duration != null' >/dev/null \
    || fail "JSON inválido: $LAST"

echo "$LAST" | jq .
ok "CDR publicado e schema válido"
