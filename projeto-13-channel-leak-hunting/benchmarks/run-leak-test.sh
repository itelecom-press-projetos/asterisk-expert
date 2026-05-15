#!/usr/bin/env bash
#
# run-leak-test.sh — Dispara 100 chamadas SIPp contra 9001@from-internal,
# que invoca LeakyDemo(). Mede contagem de canais e RSS antes/depois.
#
# Uso:
#   ./benchmarks/run-leak-test.sh leaky    # versão bugada (espera leak)
#   ./benchmarks/run-leak-test.sh fixed    # versão corrigida (espera 0)
#
# Saída:
#   BEFORE: chans=0 rss=120MB fds=340
#    [SIPp: 100 chamadas, 30s]
#   AFTER:  chans=30 rss=128MB fds=420
#   DIFF:   chans=+30 rss=+8MB fds=+80   <-- LEAK
#
# Para ambiente docker-compose, este script roda dentro do container
# "tester" com sipp instalado. Para uso direto:
#   apt install sip-tester
#

set -euo pipefail

MODE="${1:-leaky}"
TARGET_HOST="${ASTERISK_HOST:-127.0.0.1}"
TARGET_PORT="${ASTERISK_PORT:-5060}"
CALLS="${CALLS:-100}"
RATE="${RATE:-10}"        # chamadas por segundo

case "$MODE" in
	leaky|fixed) ;;
	*) echo "Uso: $0 [leaky|fixed]" >&2; exit 1 ;;
esac

echo "=========================================="
echo " run-leak-test.sh — modo: $MODE"
echo " target: $TARGET_HOST:$TARGET_PORT"
echo " calls=$CALLS rate=$RATE"
echo "=========================================="

snapshot() {
	local label="$1"
	local pid chans rss fds
	pid=$(pgrep -n asterisk || echo "")
	if [ -z "$pid" ]; then
		echo "$label: Asterisk não está rodando" >&2
		return
	fi
	chans=$(rasterisk -x "core show channels count" 2>/dev/null \
	        | awk '/active channels/ {print $1; exit}')
	rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status")
	fds=$(ls "/proc/$pid/fd" 2>/dev/null | wc -l)
	echo "$label: chans=$chans rss=${rss}kB fds=$fds"
}

# Garante que o módulo certo está carregado.
if [ "$MODE" = "leaky" ]; then
	rasterisk -x "module unload app_leaky_demo.so" 2>/dev/null || true
	make -s install-leaky
	rasterisk -x "module load app_leaky_demo.so"
else
	rasterisk -x "module unload app_leaky_demo.so" 2>/dev/null || true
	make -s install-fixed
	rasterisk -x "module load app_leaky_demo.so"
fi

sleep 1
snapshot "BEFORE"

# Dispara SIPp. Cenário UAC mínimo — sipp standard "uac" template.
# -m: total de chamadas. -r: rate. -l: limite simultâneo.
sipp -sn uac \
     -s 9001 \
     "$TARGET_HOST:$TARGET_PORT" \
     -m "$CALLS" -r "$RATE" -l 20 \
     -bg -bind_local 2>/dev/null > /tmp/sipp-leak.log || true

# Aguarda o stress terminar
sleep $(( CALLS / RATE + 5 ))

snapshot "AFTER "

echo "------------------------------------------"

if [ "$MODE" = "leaky" ]; then
	echo "ESPERADO: chans NÃO voltou a 0, rss cresceu ~5–10 MB"
else
	echo "ESPERADO: chans voltou a 0, rss estável (Δ < 1 MB)"
fi

echo "Próximo passo: rodar tests/smoke.sh para validação automatizada."
