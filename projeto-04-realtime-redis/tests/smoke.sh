#!/usr/bin/env bash
# tests/smoke.sh — valida que res_config_redis serve endpoints PJSIP do Redis.
#
# Pré-requisito: `docker compose up -d` rodando + `make` executado
# na raiz do projeto.

set -euo pipefail

REDIS_HOST="${REDIS_HOST:-localhost}"
REDIS_PORT="${REDIS_PORT:-6379}"
PREFIX="${PREFIX:-pjsip}"

RCLI() { docker compose exec -T redis redis-cli "$@"; }
ASTCLI() { docker compose exec -T asterisk asterisk -rx "$*"; }

step() { printf "\n\033[1;34m▸ %s\033[0m\n" "$*"; }
fail() { printf "\n\033[1;31m✗ FAIL: %s\033[0m\n" "$*" >&2; exit 1; }
ok()   { printf "\033[1;32m✓ %s\033[0m\n" "$*"; }

# ─────────────────────────────────────────────────────────────────
step "1/6 — popular Redis com 3 endpoints fake"
for ID in 1001 1002 1003; do
    RCLI HSET "${PREFIX}:endpoints:${ID}" \
        id           "${ID}"             \
        transport    "transport-udp"     \
        aors         "${ID}"             \
        auth         "auth${ID}"         \
        context      "from-internal"     \
        disallow     "all"               \
        allow        "ulaw,alaw,opus"    \
        direct_media "no"                \
        dtmf_mode    "rfc4733"           \
        rewrite_contact "yes"            \
        rtp_symmetric   "yes"            \
        callerid     "\"User ${ID}\" <${ID}>" >/dev/null
    RCLI HSET "${PREFIX}:auths:auth${ID}" \
        id        "auth${ID}"            \
        auth_type "userpass"             \
        username  "${ID}"                \
        password  "secret${ID}"          >/dev/null
    RCLI HSET "${PREFIX}:aors:${ID}" \
        id              "${ID}"          \
        max_contacts    "1"              \
        qualify_frequency "60"           >/dev/null
done
ok "3 endpoints + auths + aors gravados"

# ─────────────────────────────────────────────────────────────────
step "2/6 — verificar módulo carregado no Asterisk"
ASTCLI "module load res_config_redis.so" >/dev/null 2>&1 || true
ASTCLI "core show settings" | grep -qi asterisk || fail "asterisk cli não responde"
ASTCLI "module show like res_config_redis" | grep -q res_config_redis \
    || fail "res_config_redis não carregado"
ok "módulo carregado"

# ─────────────────────────────────────────────────────────────────
step "3/6 — disparar reload do PJSIP para repopular sorcery"
ASTCLI "pjsip reload" >/dev/null
sleep 1
ok "pjsip reload disparado"

# ─────────────────────────────────────────────────────────────────
step "4/6 — pjsip show endpoint 1001 (lookup via redis)"
OUT=$(ASTCLI "pjsip show endpoint 1001" 2>&1 || true)
echo "$OUT" | grep -qi '1001' || fail "endpoint 1001 não encontrado via realtime"
ok "endpoint 1001 servido pelo Redis"

# ─────────────────────────────────────────────────────────────────
step "5/6 — originate Local/9999@smoke (sanity dialplan)"
ASTCLI "channel originate Local/9999@smoke application Wait 1" >/dev/null \
    || fail "originate falhou"
sleep 2
ok "originate ok"

# ─────────────────────────────────────────────────────────────────
step "6/6 — checar contadores"
STATS=$(ASTCLI "redis stats")
echo "$STATS"
echo "$STATS" | grep -q "lookups ok" || fail "redis stats não imprime contadores"
ok "smoke completo — res_config_redis operacional"
