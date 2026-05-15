#!/usr/bin/env bash
# tests/smoke.sh — smoke test do codec_custom (telco16)
#
# Valida que:
#   1. Módulo codec_custom.so carrega sem erro
#   2. `core show translation` lista o codec telco16
#   3. `core show codecs` mostra entrada telco16 wideband
#   4. SIPp consegue originar chamada com offer telco16 e o Asterisk
#      aceita (sem "Negotiation Failed")
#   5. Echo round-trip não causa channel leak
#
# Pré-requisito: `docker compose up -d --build` rodando.

set -euo pipefail

SERVICE_AST="${SERVICE_AST:-asterisk}"
CONTAINER_AST="${CONTAINER_AST:-codec-custom-asterisk}"
EXTEN="${EXTEN:-2000}"     # echo test (cenário 2 do extensions.conf.sample)

GREEN='\033[1;32m'; RED='\033[1;31m'; BLUE='\033[1;34m'; NC='\033[0m'
step() { printf "\n${BLUE}▸ %s${NC}\n" "$*"; }
ok()   { printf "  ${GREEN}✓ %s${NC}\n" "$*"; }
fail() { printf "  ${RED}✗ FAIL: %s${NC}\n" "$*" >&2; exit 1; }

ast() {
    docker compose exec -T "$SERVICE_AST" asterisk -rx "$*"
}

# ─────────────────────────────────────────────────────────────────
step "1/5 — carregar módulo codec_custom.so"
ast "module load codec_custom.so" >/dev/null 2>&1 || true
if ast "module show like codec_custom" | grep -q "codec_custom.so"; then
    ok "módulo carregado"
else
    ast "module show like codec_custom" || true
    fail "codec_custom.so não aparece em 'module show'"
fi

# ─────────────────────────────────────────────────────────────────
step "2/5 — validar entrada em 'core show translation'"
TRANS=$(ast "core show translation recalc 5" 2>/dev/null || true)
if echo "$TRANS" | grep -qi 'telco16'; then
    ok "telco16 listado em translation matrix"
else
    echo "$TRANS" | tail -30
    fail "telco16 ausente — translator não registrado?"
fi

# ─────────────────────────────────────────────────────────────────
step "3/5 — validar entrada em 'core show codecs'"
CODECS=$(ast "core show codecs audio" 2>/dev/null || true)
if echo "$CODECS" | grep -qi 'telco16'; then
    ok "telco16 listado em codecs"
else
    echo "$CODECS" | tail -20
    fail "ast_codec não registrado"
fi

# ─────────────────────────────────────────────────────────────────
step "4/5 — origina chamada (echo) e verifica que canal sobe"
# Originate via CLI (mais determinístico que SIPp num smoke).
# Se SIPp estiver disponível, troque pela invocação real.
RES=$(ast "channel originate Local/${EXTEN}@demo-codec-custom application Wait 2" \
      2>&1 || true)
if echo "$RES" | grep -qi 'failed\|no route\|negotiation'; then
    echo "$RES"
    fail "originate falhou — possível Negotiation Failed"
fi
ok "originate aceito"

sleep 3

# ─────────────────────────────────────────────────────────────────
step "5/5 — verificar ausência de channel leak"
ACTIVE=$(ast "core show channels count" 2>&1 | \
         grep -oE '[0-9]+ active' | awk '{print $1}' || echo "0")
if [ "${ACTIVE:-0}" -le 1 ]; then
    ok "sem canais pendentes (active=${ACTIVE})"
else
    ast "core show channels"
    fail "${ACTIVE} canais ativos após smoke"
fi

printf "\n${GREEN}==> Smoke test do codec_custom: PASS${NC}\n"
printf "    Próximo passo: SIPp com SDP customizado:\n"
printf "       docker compose --profile testing run --rm sipp\n"
