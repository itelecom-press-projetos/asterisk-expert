#!/usr/bin/env bash
# =====================================================================
# multi-tenant-isolation.sh — smoke test do isolamento entre tenants.
#
# Capitulo 32 / Projeto 07 — Asterisk 22 Especialista (iTelecom Press).
#
# Cenarios em paralelo (60s):
#   1. acme-100   -->  acme-101    (legitimo, deve completar)
#   2. contoso-200 --> contoso-201 (legitimo, deve completar)
#   3. acme-100   -->  contoso-200 (CROSS-TENANT, deve falhar/hangup)
#   4. initech-300 --> acme-100    (CROSS-TENANT, deve falhar/hangup)
#
# Assercoes (todas precisam passar para o teste sair OK):
#   A. CDR(tenant_id='acme')    so' lista chamadas acme       (view cdr_acme)
#   B. CDR(tenant_id='contoso') so' lista chamadas contoso    (view cdr_contoso)
#   C. Gravacoes vivem em /recordings/<tenant>/ — nunca cruzam.
#   D. Logs em /var/log/asterisk/<tenant>/full nao mencionam outro tenant.
#   E. Tentativas cross-tenant aparecem como BLOCKED no log do tenant origem.
# =====================================================================

set -euo pipefail

ASTERISK_HOST="${ASTERISK_HOST:-127.0.0.1}"
PG_HOST="${PG_HOST:-127.0.0.1}"
PG_USER_ACME="${PG_USER_ACME:-cdr_reader_acme}"
PG_USER_CONTOSO="${PG_USER_CONTOSO:-cdr_reader_contoso}"
PG_PASS_ACME="${PG_PASS_ACME:-CHANGE_ME_acme_reader}"
PG_PASS_CONTOSO="${PG_PASS_CONTOSO:-CHANGE_ME_contoso_reader}"
PG_DB="${PG_DB:-asterisk}"
REC_BASE="${REC_BASE:-./recordings}"
LOG_BASE="${LOG_BASE:-./logs}"
DURATION="${DURATION:-60}"

OK=0
FAIL=0

pass() { echo "  [PASS] $*"; OK=$((OK+1)); }
fail() { echo "  [FAIL] $*"; FAIL=$((FAIL+1)); }

# ---------------------------------------------------------------------
# 0) Pre-condicoes
# ---------------------------------------------------------------------
echo "==> Pre-flight"
command -v sipp  >/dev/null 2>&1 || { echo "sipp nao encontrado (apt install sip-tester)"; exit 1; }
command -v psql  >/dev/null 2>&1 || { echo "psql nao encontrado"; exit 1; }
[[ -f tests/sipp-acme.xml    ]] || { echo "tests/sipp-acme.xml ausente"; exit 1; }
[[ -f tests/sipp-contoso.xml ]] || { echo "tests/sipp-contoso.xml ausente"; exit 1; }

# ---------------------------------------------------------------------
# 1) Disparar cenarios em paralelo (background)
# ---------------------------------------------------------------------
echo "==> Disparando trafego ${DURATION}s"
mkdir -p ./tests/out

# Legitimos
sipp -sf tests/sipp-acme.xml    -s acme-101    "${ASTERISK_HOST}:5070" \
     -m 30 -r 1 -d "${DURATION}000" -trace_msg \
     -message_file ./tests/out/acme-legit.log \
     -bg >/dev/null

sipp -sf tests/sipp-contoso.xml -s contoso-201 "${ASTERISK_HOST}:5071" \
     -m 30 -r 1 -d "${DURATION}000" -trace_msg \
     -message_file ./tests/out/contoso-legit.log \
     -bg >/dev/null

# Cross-tenant (acme trying to call contoso)
sipp -sf tests/sipp-acme.xml    -s 200         "${ASTERISK_HOST}:5070" \
     -m 10 -r 1 -d 2000 -trace_msg \
     -message_file ./tests/out/acme-cross.log \
     -bg >/dev/null

# Cross-tenant (initech trying to call acme)
sipp -sf tests/sipp-acme.xml    -s 100         "${ASTERISK_HOST}:5072" \
     -m 10 -r 1 -d 2000 -trace_msg \
     -message_file ./tests/out/initech-cross.log \
     -bg >/dev/null

echo "    aguardando ${DURATION}s + 10s graca..."
sleep $((DURATION + 10))

# Garantir que sipp terminou
pkill -f sipp 2>/dev/null || true

# ---------------------------------------------------------------------
# 2) Assercao A — view cdr_acme so' lista acme
# ---------------------------------------------------------------------
echo "==> A) cdr_acme isolada"
ACME_LEAK=$(PGPASSWORD="$PG_PASS_ACME" psql -h "$PG_HOST" -U "$PG_USER_ACME" \
    -d "$PG_DB" -tAc \
    "SELECT COUNT(*) FROM cdr_acme WHERE tenant_id <> 'acme';" 2>/dev/null || echo "ERR")
if [[ "$ACME_LEAK" == "0" ]]; then
    pass "cdr_acme so' contem tenant_id='acme'"
else
    fail "cdr_acme tem leak: linhas com tenant != acme = $ACME_LEAK"
fi

# Tentar SELECT cross-tenant — DEVE falhar (sem permissao)
CROSS_DENY=$(PGPASSWORD="$PG_PASS_ACME" psql -h "$PG_HOST" -U "$PG_USER_ACME" \
    -d "$PG_DB" -tAc \
    "SELECT 1 FROM cdr_contoso LIMIT 1;" 2>&1 || true)
if echo "$CROSS_DENY" | grep -qiE 'permission denied|does not exist'; then
    pass "reader_acme bloqueado de cdr_contoso (permission denied)"
else
    fail "reader_acme conseguiu ler cdr_contoso: $CROSS_DENY"
fi

# ---------------------------------------------------------------------
# 3) Assercao B — view cdr_contoso isolada
# ---------------------------------------------------------------------
echo "==> B) cdr_contoso isolada"
CONTOSO_LEAK=$(PGPASSWORD="$PG_PASS_CONTOSO" psql -h "$PG_HOST" -U "$PG_USER_CONTOSO" \
    -d "$PG_DB" -tAc \
    "SELECT COUNT(*) FROM cdr_contoso WHERE tenant_id <> 'contoso';" 2>/dev/null || echo "ERR")
if [[ "$CONTOSO_LEAK" == "0" ]]; then
    pass "cdr_contoso so' contem tenant_id='contoso'"
else
    fail "cdr_contoso tem leak: linhas com tenant != contoso = $CONTOSO_LEAK"
fi

# ---------------------------------------------------------------------
# 4) Assercao C — gravacoes em paths distintos
# ---------------------------------------------------------------------
echo "==> C) recordings em paths distintos"
ACME_RECS=$(find "${REC_BASE}/acme" -name '*.wav' 2>/dev/null | wc -l)
CONTOSO_RECS=$(find "${REC_BASE}/contoso" -name '*.wav' 2>/dev/null | wc -l)
CROSS_RECS=$(find "${REC_BASE}/acme" -name '*contoso*' -o \
                  -path "${REC_BASE}/contoso/*acme*" 2>/dev/null | wc -l)
if [[ "$ACME_RECS" -gt 0 && "$CONTOSO_RECS" -gt 0 && "$CROSS_RECS" -eq 0 ]]; then
    pass "acme=${ACME_RECS} contoso=${CONTOSO_RECS} cross=0"
else
    fail "recordings: acme=${ACME_RECS} contoso=${CONTOSO_RECS} cross=${CROSS_RECS}"
fi

# Permissoes do diretorio
PERM=$(stat -c '%a' "${REC_BASE}/acme" 2>/dev/null || stat -f '%Lp' "${REC_BASE}/acme" 2>/dev/null || echo "???")
if [[ "$PERM" == "700" ]]; then
    pass "recordings/acme chmod 700"
else
    fail "recordings/acme chmod=${PERM} (esperado 700)"
fi

# ---------------------------------------------------------------------
# 5) Assercao D — logs por tenant nao referenciam outro tenant
# ---------------------------------------------------------------------
echo "==> D) logs separados"
for SELF in acme contoso initech; do
    LOG="${LOG_BASE}/${SELF}/full"
    [[ -f "$LOG" ]] || { fail "log ausente: $LOG"; continue; }
    LEAK=0
    for OTHER in acme contoso initech; do
        [[ "$SELF" == "$OTHER" ]] && continue
        if grep -qE "TENANT_ID=${OTHER}\b" "$LOG" 2>/dev/null; then
            LEAK=$((LEAK+1))
        fi
    done
    if [[ "$LEAK" -eq 0 ]]; then
        pass "log ${SELF}/full sem referencias cross-tenant"
    else
        fail "log ${SELF}/full referencia ${LEAK} outros tenants"
    fi
done

# ---------------------------------------------------------------------
# 6) Assercao E — tentativas cross-tenant aparecem como BLOCKED
# ---------------------------------------------------------------------
echo "==> E) cross-tenant blocked no log"
BLOCKED=$(grep -c 'BLOCKED cross-tenant' "${LOG_BASE}/acme/full" 2>/dev/null || echo 0)
if [[ "$BLOCKED" -gt 0 ]]; then
    pass "${BLOCKED} tentativas cross-tenant bloqueadas em acme/full"
else
    fail "nenhuma linha 'BLOCKED cross-tenant' em acme/full"
fi

# ---------------------------------------------------------------------
# Sumario
# ---------------------------------------------------------------------
echo ""
echo "==================================================================="
echo "  RESULTADO: ${OK} PASS, ${FAIL} FAIL"
echo "==================================================================="
exit $((FAIL > 0 ? 1 : 0))
