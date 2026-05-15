#!/usr/bin/env bash
# =====================================================================
# provision-tenant.sh — cria tenant novo de forma IDEMPOTENTE.
#
# Capitulo 32 / Projeto 07 — Asterisk 22 Especialista (iTelecom Press).
#
# O que faz:
#   1. Acrescenta sections em pjsip.conf (templates + N endpoints).
#   2. Acrescenta context <tenant>-internal em extensions.conf.
#   3. Cria role + view Postgres com GRANT SELECT.
#   4. Cria diretorios /var/log/asterisk/<tenant>/ e
#      /var/spool/asterisk/recordings/<tenant>/.
#   5. Recarrega Asterisk (pjsip reload + dialplan reload).
#
# Uso:
#   ./scripts/provision-tenant.sh <TENANT_ID> <EXT_BASE> [EXT_COUNT=5] [PORT]
#
#   TENANT_ID  — slug [a-z0-9-]{3,32}, ex: acme, foobar-pme
#   EXT_BASE   — base de ramal (100, 200, 300, 400...)
#   EXT_COUNT  — quantos ramais criar (default 5)
#   PORT       — porta SIP UDP (default: 5070 + offset por tenant)
#
# Exemplo:
#   ./scripts/provision-tenant.sh foobar 400 5 5073
#
# Re-executar e' seguro: cada bloco verifica se ja' existe.
# =====================================================================

set -euo pipefail

TENANT_ID="${1:-}"
EXT_BASE="${2:-}"
EXT_COUNT="${3:-5}"
SIP_PORT="${4:-}"

PJSIP_CONF="${PJSIP_CONF:-/etc/asterisk/pjsip.conf}"
EXTEN_CONF="${EXTEN_CONF:-/etc/asterisk/extensions.conf}"
PG_HOST="${PG_HOST:-postgres}"
PG_USER="${PG_USER:-postgres}"
PG_DB="${PG_DB:-asterisk}"
REC_BASE="${REC_BASE:-/var/spool/asterisk/recordings}"
LOG_BASE="${LOG_BASE:-/var/log/asterisk}"

# ---------------------------------------------------------------------
# Validacao defensiva (sem isso, path traversal e SQL injection ficam triviais)
# ---------------------------------------------------------------------
if [[ -z "$TENANT_ID" || -z "$EXT_BASE" ]]; then
    echo "Uso: $0 <TENANT_ID> <EXT_BASE> [EXT_COUNT=5] [PORT]" >&2
    exit 2
fi

if ! [[ "$TENANT_ID" =~ ^[a-z0-9-]{3,32}$ ]]; then
    echo "ERRO: TENANT_ID invalido (regex ^[a-z0-9-]{3,32}\$): $TENANT_ID" >&2
    exit 2
fi

if ! [[ "$EXT_BASE" =~ ^[0-9]{2,6}$ ]]; then
    echo "ERRO: EXT_BASE deve ser numerico (2-6 digitos): $EXT_BASE" >&2
    exit 2
fi

if ! [[ "$EXT_COUNT" =~ ^[0-9]+$ ]] || [ "$EXT_COUNT" -lt 1 ] || [ "$EXT_COUNT" -gt 999 ]; then
    echo "ERRO: EXT_COUNT deve estar em [1,999]" >&2
    exit 2
fi

# Porta default cresce em offset por tenant ja' provisionado.
if [[ -z "$SIP_PORT" ]]; then
    # heuristica: 5070 + nro de transport-tenant- ja' existentes
    OFFSET=$(grep -c '^\[transport-tenant-' "$PJSIP_CONF" 2>/dev/null || echo 0)
    SIP_PORT=$((5070 + OFFSET))
fi

echo "==> Provisionando tenant '${TENANT_ID}' (ramais ${EXT_BASE}..$((EXT_BASE + EXT_COUNT - 1)), porta UDP ${SIP_PORT})"

# ---------------------------------------------------------------------
# 1) pjsip.conf — append idempotente
# ---------------------------------------------------------------------
if grep -q "^\[transport-tenant-${TENANT_ID}\]" "$PJSIP_CONF"; then
    echo "    [skip] pjsip ja' tem transport-tenant-${TENANT_ID}"
else
    echo "    [add] pjsip transport + templates + ${EXT_COUNT} endpoints"
    {
        echo ""
        echo "; --- BEGIN tenant ${TENANT_ID} (provisionado $(date -u +%FT%TZ)) ---"
        echo "[transport-tenant-${TENANT_ID}]"
        echo "type = transport"
        echo "protocol = udp"
        echo "bind = 0.0.0.0:${SIP_PORT}"
        echo ""
        echo "[${TENANT_ID}_endpoint_template](!)"
        echo "type = endpoint"
        echo "transport = transport-tenant-${TENANT_ID}"
        echo "context = ${TENANT_ID}-internal"
        echo "disallow = all"
        echo "allow = ulaw,alaw,g722"
        echo "direct_media = no"
        echo "force_rport = yes"
        echo "rewrite_contact = yes"
        echo "rtp_symmetric = yes"
        echo "trust_id_inbound = yes"
        echo "language = pt_BR"
        echo "accountcode = ${TENANT_ID}"
        echo "set_var = TENANT_ID=${TENANT_ID}"
        echo "set_var = RECORDINGS_BASE=${REC_BASE}"
        echo "dtmf_mode = rfc4733"
        echo ""
        echo "[${TENANT_ID}_aor_template](!)"
        echo "type = aor"
        echo "max_contacts = 2"
        echo "qualify_frequency = 60"
        echo ""
        echo "[${TENANT_ID}_auth_template](!)"
        echo "type = auth"
        echo "auth_type = userpass"
        echo ""

        for i in $(seq 0 $((EXT_COUNT - 1))); do
            EXT=$((EXT_BASE + i))
            EP="${TENANT_ID}-${EXT}"
            cat <<EOF
[${EP}](${TENANT_ID}_endpoint_template)
auth = ${EP}-auth
aors = ${EP}
callerid = "${TENANT_ID^^} ${EXT}" <${EXT}>

[${EP}-auth](${TENANT_ID}_auth_template)
username = ${EP}
password = CHANGE_ME_${EP}

[${EP}](${TENANT_ID}_aor_template)

EOF
        done

        echo "; --- END tenant ${TENANT_ID} ---"
    } >> "$PJSIP_CONF"
fi

# ---------------------------------------------------------------------
# 2) extensions.conf — append idempotente
# ---------------------------------------------------------------------
if grep -q "^\[${TENANT_ID}-internal\]" "$EXTEN_CONF"; then
    echo "    [skip] extensions ja' tem [${TENANT_ID}-internal]"
else
    echo "    [add] extensions [${TENANT_ID}-internal]"
    EXT_HEAD=$(printf "%d" "$EXT_BASE")
    # pattern: primeiro digito do EXT_BASE + N restantes
    FIRST_DIGIT="${EXT_HEAD:0:1}"
    REST_DIGITS=$((${#EXT_HEAD} - 1))
    PATTERN_X=$(printf '%*s' "$REST_DIGITS" '' | tr ' ' 'X')
    PATTERN="_${FIRST_DIGIT}${PATTERN_X}"
    {
        echo ""
        echo "; --- BEGIN tenant ${TENANT_ID} (provisionado $(date -u +%FT%TZ)) ---"
        echo "[${TENANT_ID}-internal]"
        echo "exten => ${PATTERN},1,NoOp(tenant=${TENANT_ID} ramal=\${EXTEN})"
        echo " same => n,Set(CDR(accountcode)=${TENANT_ID})"
        echo " same => n,Set(CDR(tenant_id)=${TENANT_ID})"
        echo " same => n,Gosub(sub-call-handling,s,1(${TENANT_ID},\${EXTEN}))"
        echo " same => n,Dial(PJSIP/${TENANT_ID}-\${EXTEN},30)"
        echo " same => n,Hangup()"
        echo "exten => h,1,NoOp(hangup tenant=${TENANT_ID} uid=\${UNIQUEID})"
        echo "; --- END tenant ${TENANT_ID} ---"
    } >> "$EXTEN_CONF"
fi

# ---------------------------------------------------------------------
# 3) Postgres — role + view (defense in depth)
# ---------------------------------------------------------------------
echo "    [pg]  CREATE VIEW cdr_${TENANT_ID} + role cdr_reader_${TENANT_ID}"
PGPASSWORD="${PG_PASSWORD:-postgres}" psql \
    -h "$PG_HOST" -U "$PG_USER" -d "$PG_DB" -v ON_ERROR_STOP=1 <<SQL
DO \$\$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdr_reader_${TENANT_ID}') THEN
        CREATE ROLE cdr_reader_${TENANT_ID} LOGIN PASSWORD 'CHANGE_ME_${TENANT_ID}_reader';
    END IF;
END \$\$;

CREATE OR REPLACE VIEW cdr_${TENANT_ID}
  WITH (security_barrier = true) AS
  SELECT * FROM cdr WHERE tenant_id = '${TENANT_ID}'
  WITH CHECK OPTION;

GRANT CONNECT ON DATABASE ${PG_DB} TO cdr_reader_${TENANT_ID};
GRANT USAGE   ON SCHEMA public      TO cdr_reader_${TENANT_ID};
GRANT SELECT  ON cdr_${TENANT_ID}   TO cdr_reader_${TENANT_ID};
SQL

# ---------------------------------------------------------------------
# 4) Diretorios por tenant (logs + recordings) — chmod 700
# ---------------------------------------------------------------------
install -d -m 0700 -o asterisk -g asterisk "${REC_BASE}/${TENANT_ID}" 2>/dev/null \
    || mkdir -p "${REC_BASE}/${TENANT_ID}"
install -d -m 0700 -o asterisk -g asterisk "${LOG_BASE}/${TENANT_ID}" 2>/dev/null \
    || mkdir -p "${LOG_BASE}/${TENANT_ID}"
echo "    [fs]  ${REC_BASE}/${TENANT_ID}/ e ${LOG_BASE}/${TENANT_ID}/ prontos"

# ---------------------------------------------------------------------
# 5) Reload Asterisk (so' se asterisk estiver de pe')
# ---------------------------------------------------------------------
if command -v asterisk >/dev/null 2>&1 && asterisk -rx "core show version" >/dev/null 2>&1; then
    echo "    [ast] pjsip reload + dialplan reload"
    asterisk -rx "pjsip reload"
    asterisk -rx "dialplan reload"
else
    echo "    [warn] asterisk nao detectado. Faca reload manual:"
    echo "           asterisk -rx 'pjsip reload && dialplan reload'"
fi

echo "==> tenant '${TENANT_ID}' OK."
