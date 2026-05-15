#!/usr/bin/env bash
#
# smoke.sh — Valida o ciclo completo:
#   1) Carrega versão LEAKY, dispara carga, confirma que há leak.
#   2) Recompila com FIXED, repete carga, confirma que counter zera.
#
# Critério de sucesso:
#   - leaky:   diff_channels >= 20 (leak reproduzido)
#   - fixed:   diff_channels == 0  (leak ausente)
#
# Saída:
#   OK: leak reproduzido com leaky (diff=30) e zerado com fixed (diff=0)
#

set -euo pipefail

cd "$(dirname "$0")/.."

PASS=0
FAIL=0

assert_eq() {
	local label="$1" expected="$2" actual="$3"
	if [ "$actual" = "$expected" ]; then
		echo "  ✓ $label: $actual (esperado $expected)"
		PASS=$((PASS+1))
	else
		echo "  ✗ $label: $actual (esperado $expected)"
		FAIL=$((FAIL+1))
	fi
}

assert_ge() {
	local label="$1" min="$2" actual="$3"
	if [ "$actual" -ge "$min" ]; then
		echo "  ✓ $label: $actual >= $min"
		PASS=$((PASS+1))
	else
		echo "  ✗ $label: $actual < $min"
		FAIL=$((FAIL+1))
	fi
}

snapshot_channels() {
	rasterisk -x "core show channels count" 2>/dev/null \
		| awk '/active channels/ {print $1; exit}'
}

run_load() {
	local mode="$1"
	make -s "install-$mode" >/dev/null
	rasterisk -x "module unload app_leaky_demo.so" 2>/dev/null || true
	rasterisk -x "module load app_leaky_demo.so" >/dev/null

	sleep 1
	local before; before=$(snapshot_channels)

	sipp -sn uac -s 9001 127.0.0.1 -m 50 -r 10 -l 20 \
	     -bg -bind_local >/dev/null 2>&1 || true
	sleep 10

	local after; after=$(snapshot_channels)
	echo "$((after - before))"
}

echo "==> Build dos dois módulos"
make -s all

echo ""
echo "==> [1/2] Teste LEAKY (espera-se diff_channels >= 20)"
DIFF_LEAKY=$(run_load leaky)
assert_ge "diff_channels (leaky)" 20 "$DIFF_LEAKY"

# Limpa estado entre testes — restart é simplificação OK em ambiente de teste.
rasterisk -x "core restart now" >/dev/null 2>&1 || true
sleep 5

echo ""
echo "==> [2/2] Teste FIXED (espera-se diff_channels == 0)"
DIFF_FIXED=$(run_load fixed)
assert_eq "diff_channels (fixed)" 0 "$DIFF_FIXED"

echo ""
echo "============================================="
echo " SMOKE TEST: $PASS passou, $FAIL falhou"
echo "============================================="

if [ "$FAIL" -eq 0 ]; then
	echo "OK: leak reproduzido com leaky (diff=$DIFF_LEAKY) e"
	echo "    zerado com fixed (diff=$DIFF_FIXED)"
	exit 0
else
	echo "FALHA: ver detalhes acima"
	exit 1
fi
