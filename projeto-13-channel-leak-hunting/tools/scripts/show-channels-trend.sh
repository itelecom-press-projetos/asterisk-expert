#!/usr/bin/env bash
#
# show-channels-trend.sh — Loga a contagem de canais ativos em CSV
# a cada N segundos. Use para gerar séries históricas baratas que
# tornam óbvio o crescimento monotônico do leak.
#
# Uso:
#   ./tools/scripts/show-channels-trend.sh                    # 5s, infinito
#   ./tools/scripts/show-channels-trend.sh 10 /tmp/trend.csv  # 10s, arquivo
#   INTERVAL=2 DURATION=600 ./tools/scripts/show-channels-trend.sh
#
# Saída CSV:
#   timestamp,epoch,active_channels,rss_kb,fd_count
#
# Plot rápido (Python):
#   import pandas as pd, matplotlib.pyplot as plt
#   df = pd.read_csv("/tmp/trend.csv")
#   df.plot(x="epoch", y=["active_channels","rss_kb"], secondary_y="rss_kb")
#

set -euo pipefail

INTERVAL="${1:-${INTERVAL:-5}}"
OUTPUT="${2:-${OUTPUT:-/dev/stdout}}"
DURATION="${DURATION:-0}"   # 0 = infinito

PID="$(pgrep -n asterisk || true)"
if [ -z "$PID" ]; then
	echo "ERRO: Asterisk não está rodando" >&2
	exit 1
fi

# Cabeçalho
if [ "$OUTPUT" != "/dev/stdout" ]; then
	echo "timestamp,epoch,active_channels,rss_kb,fd_count" > "$OUTPUT"
else
	echo "timestamp,epoch,active_channels,rss_kb,fd_count"
fi

START=$(date +%s)

while true; do
	NOW=$(date +%s)
	if [ "$DURATION" -gt 0 ] && [ "$((NOW - START))" -ge "$DURATION" ]; then
		break
	fi

	TS=$(date -Iseconds)

	# Contagem de canais (do CLI do Asterisk).
	# Saída típica: "47 active channels" ou "0 active channels"
	CHANNELS=$(rasterisk -x "core show channels count" 2>/dev/null \
	           | awk '/active channels/ {print $1; exit}')
	CHANNELS="${CHANNELS:-NA}"

	# RSS em kB
	RSS=$(awk '/^VmRSS:/ {print $2}' "/proc/$PID/status" 2>/dev/null || echo "NA")

	# Contagem de file descriptors
	FDS=$(ls "/proc/$PID/fd" 2>/dev/null | wc -l || echo "NA")

	LINE="$TS,$NOW,$CHANNELS,$RSS,$FDS"
	if [ "$OUTPUT" != "/dev/stdout" ]; then
		echo "$LINE" >> "$OUTPUT"
	else
		echo "$LINE"
	fi

	sleep "$INTERVAL"
done

echo "==> Coleta finalizada após ${DURATION}s" >&2
