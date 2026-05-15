#!/usr/bin/env bash
# =====================================================================
# destroy-tenant.sh — remove tenant de forma controlada (idempotente).
#
# O que faz:
#   1. Remove blocos BEGIN/END do tenant em pjsip.conf e extensions.conf.
#   2. DROP VIEW cdr_<tenant> + DROP ROLE cdr_reader_<tenant>.
#   3. (Opcional) tar.gz dos diretorios /var/log /var/spool antes de
#      apagar; controlado por flag PURGE_DATA=1.
#   4. Reload Asterisk.
#
# Uso:
#   ./scripts/destroy-tenant.sh <TENANT_ID>
#   PURGE_DATA=1 ./scripts/destroy-tenant.sh <TENANT_ID>
#
# !! NAO apaga linhas da tabela cdr — historico fica preservado.
#    Cliente pediu remocao LGPD: rode manual:
#      DELETE FROM cdr WHERE tenant_id = '<TENANT_ID>';
# =====================================================================

set -euo pipefail

TENANT_ID="${1:-}"
PJSIP_CONF="${PJSIP_CONF:-/etc/asterisk/pjsip.conf}"
EXTEN_CONF="${EXTEN_CONF:-/etc/asterisk/extensions.conf}"
PG_HOST="${PG_HOST:-postgres}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-asterisk}"
REC_BASE="${REC_BASE:-/var/spool/asterisk/recordings}"
LOG_BASE="${LOG_BASE:-/var/log/asterisk}"
PURGE_DATA="${PURGE_DATA:-0}"

if [[ -z "$TENANT_ID" ]]; then
    echo "Uso: $0 <TENANT_ID>" >&2
    exit 2
fi
if ! [[ "$TENANT_ID" =~ ^[a-z0-9-]{3,32}$ ]]; then
    echo "ERRO: TENANT_ID invalido: $TENANT_ID" >&2
    exit 2
fi

echo "==> Removendo tenant '${TENANT_ID}'"

# ---------------------------------------------------------------------
# 1) Backup dos arquivos antes de editar
# ---------------------------------------------------------------------
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
cp -a "$PJSIP_CONF" "${PJSIP_CONF}.bak-${STAMP}" 2>/dev/null || true
cp -a "$EXTEN_CONF" "${EXTEN_CONF}.bak-${STAMP}" 2>/dev/null || true

# ---------------------------------------------------------------------
# 2) Remover blocos BEGIN/END tenant <id>
#    (provision-tenant.sh marca explicitamente o range)
# ---------------------------------------------------------------------
remove_block() {
    local file="$1"
    local marker_begin="; --- BEGIN tenant ${TENANT_ID} "
    local marker_end="; --- END tenant ${TENANT_ID} ---"
    if grep -qF "$marker_begin" "$file" 2>/dev/null; then
        # Apaga do begin ao end inclusive
        awk -v b="$marker_begin" -v e="$marker_end" '
            index($0, b) { skip=1 }
            !skip
            index($0, e) { skip=0; next }
        ' "$file" > "${file}.tmp" && mv "${file}.tmp" "$file"
        echo "    [del] bloco removido de $file"
    else
        echo "    [skip] $file nao tem bloco BEGIN/END do tenant ${TENANT_ID}"
    fi
}

remove_block "$PJSIP_CONF"
remove_block "$EXTEN_CONF"

# ---------------------------------------------------------------------
# 3) Drop role + view Postgres
# ---------------------------------------------------------------------
echo "    [pg]  DROP VIEW cdr_${TENANT_ID} + DROP ROLE cdr_reader_${TENANT_ID}"
PGPASSWORD="${PG_PASSWORD:-postgres}" psql \
    -h "$PG_HOST" -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=0 <<SQL || true
DROP VIEW IF EXISTS cdr_${TENANT_ID};
REVOKE ALL ON DATABASE ${PG_DB} FROM cdr_reader_${TENANT_ID};
DROP ROLE IF EXISTS cdr_reader_${TENANT_ID};
SQL

# ---------------------------------------------------------------------
# 4) Dados em disco — preservar (default) ou purgar (PURGE_DATA=1)
# ---------------------------------------------------------------------
if [[ "$PURGE_DATA" == "1" ]]; then
    ARCH="/tmp/tenant-${TENANT_ID}-${STAMP}.tar.gz"
    echo "    [fs]  arquivando logs/recordings em ${ARCH}"
    tar -czf "$ARCH" \
        -C / "var/log/asterisk/${TENANT_ID}" \
             "var/spool/asterisk/recordings/${TENANT_ID}" 2>/dev/null || true
    rm -rf "${REC_BASE:?}/${TENANT_ID}" "${LOG_BASE:?}/${TENANT_ID}"
    echo "    [fs]  diretorios apagados (arquivo em ${ARCH})"
else
    echo "    [keep] /var/log /var/spool preservados (use PURGE_DATA=1 para apagar)"
fi

# ---------------------------------------------------------------------
# 5) Reload Asterisk
# ---------------------------------------------------------------------
if command -v asterisk >/dev/null 2>&1 && asterisk -rx "core show version" >/dev/null 2>&1; then
    asterisk -rx "pjsip reload"
    asterisk -rx "dialplan reload"
    echo "    [ast] reload OK"
fi

echo "==> tenant '${TENANT_ID}' removido."
