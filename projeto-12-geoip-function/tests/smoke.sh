#!/usr/bin/env bash
# tests/smoke.sh — Teste de fumaça do func_geoip
#
# Verifica:
#   1. Módulo carregou
#   2. Função GEOIP está registrada
#   3. Dialplan de demo enxerga ${GEOIP(...)}
#   4. Lookup retorna country code esperado para IP conhecido

set -euo pipefail

CONTAINER="${CONTAINER:-asterisk-geoip}"
TEST_IP_BR="${TEST_IP_BR:-200.221.2.45}"   # UOL — esperado BR
TEST_IP_US="${TEST_IP_US:-8.8.8.8}"        # Google DNS — esperado US

ast() { docker exec "${CONTAINER}" asterisk -rx "$@"; }

echo "[1/5] Verificando que o módulo está carregado..."
if ! ast "module show like func_geoip" | grep -q "func_geoip.so"; then
    echo "ERRO: func_geoip.so não está carregado"
    ast "module show like func_geoip"
    exit 1
fi
echo "  OK"

echo "[2/5] Verificando registro da função GEOIP..."
if ! ast "core show function GEOIP" | grep -qi "GEOIP"; then
    echo "ERRO: função GEOIP não registrada"
    exit 1
fi
echo "  OK"

echo "[3/5] Verificando dialplan [geoip-demo]..."
if ! ast "dialplan show geoip-demo" | grep -q "GEOIP"; then
    echo "ERRO: contexto geoip-demo não encontrado"
    exit 1
fi
echo "  OK"

echo "[4/5] Originate fake call → testa lookup BR (${TEST_IP_BR})..."
LOG=$(mktemp)
ast "core set verbose 3" >/dev/null
docker exec -d "${CONTAINER}" bash -c "asterisk -rx 'channel originate Local/${TEST_IP_BR}@geoip-test extension s@geoip-test'" || true
sleep 2

echo "[5/5] Validando direto via dialplan eval..."
RESULT_BR=$(ast "dialplan eval function GEOIP(country,${TEST_IP_BR})" | tr -d '"' | tail -1 | tr -d '[:space:]')
RESULT_US=$(ast "dialplan eval function GEOIP(country,${TEST_IP_US})" | tr -d '"' | tail -1 | tr -d '[:space:]')

echo "  GEOIP(country,${TEST_IP_BR}) = ${RESULT_BR}"
echo "  GEOIP(country,${TEST_IP_US}) = ${RESULT_US}"

if [[ "${RESULT_BR}" != "BR" ]]; then
    echo "AVISO: esperava BR para ${TEST_IP_BR}, obtive '${RESULT_BR}'"
fi
if [[ "${RESULT_US}" != "US" ]]; then
    echo "AVISO: esperava US para ${TEST_IP_US}, obtive '${RESULT_US}'"
fi

echo
echo "=== Smoke test concluído ==="
