#!/usr/bin/env bash
# run-tuned.sh
#
# Aplica confbridge-tuned.conf, dispara mesma carga do baseline e coleta
# pidstat. Saida em benchmarks/results/tuned-pidstat.txt.
#
# Espera que run-baseline.sh tenha sido rodado antes (para comparacao).

set -euo pipefail

TARGET="${1:-127.0.0.1}"
ROOMS="${2:-5}"
PARTS_PER_ROOM="${3:-10}"
DUR="${DUR:-60}"
START_ROOM="${START_ROOM:-7000}"
RESULTS_DIR="$(dirname "$0")/results"

mkdir -p "$RESULTS_DIR"

echo "[*] tuned: $ROOMS salas x $PARTS_PER_ROOM partic = $((ROOMS*PARTS_PER_ROOM)) chamadas"
echo "[*] target=$TARGET duracao=${DUR}s"

# Aplicar config tuned
rm -f "$(dirname "$0")/../etc/confbridge.conf"
ln -sf confbridge-tuned.conf "$(dirname "$0")/../etc/confbridge.conf"

# Reload
docker compose exec -T asterisk asterisk -rx 'module reload app_confbridge.so'

# Validar perfil ativo
echo "[*] perfil softmix carregado:"
docker compose exec -T asterisk asterisk -rx 'confbridge show profile bridge default' \
    | grep -E '(Sample|Talker|Mixing)'

sleep 2

ASTPID=$(docker compose exec -T asterisk pgrep -f /usr/sbin/asterisk | head -1 | tr -d '\r')
if [ -z "$ASTPID" ]; then
    echo "[fatal] PID Asterisk nao encontrado" >&2
    exit 1
fi
echo "[*] Asterisk PID=$ASTPID"

# pidstat em background
docker compose exec -T asterisk pidstat -u -r -p "$ASTPID" 1 "$DUR" \
    > "$RESULTS_DIR/tuned-pidstat.txt" &
PIDSTAT_BG=$!

# Snapshot
docker compose exec -T asterisk asterisk -rx 'core show channels count' \
    > "$RESULTS_DIR/tuned-ast-start.txt"

# SIPp
SIPP_PIDS=()
for room in $(seq 0 $((ROOMS-1))); do
    DEST=$((START_ROOM + room))
    docker compose exec -T sipp sipp -sf "/scenarios/sipp-conf-stress.xml" \
        -s "$DEST" \
        -d "$((DUR*1000))" \
        -l "$PARTS_PER_ROOM" \
        -m "$PARTS_PER_ROOM" \
        -r 5 -rp 1000 \
        -trace_err -error_file "/results/sipp-tuned-${DEST}-err.log" \
        "$TARGET":5060 > "$RESULTS_DIR/sipp-tuned-${DEST}.log" 2>&1 &
    SIPP_PIDS+=($!)
done

wait "$PIDSTAT_BG"

docker compose exec -T asterisk asterisk -rx 'core show channels count' \
    > "$RESULTS_DIR/tuned-ast-end.txt"
docker compose exec -T asterisk asterisk -rx 'bridge show all' \
    >> "$RESULTS_DIR/tuned-ast-end.txt"

for p in "${SIPP_PIDS[@]}"; do
    wait "$p" || true
done

echo "[ok] tuned coletado em $RESULTS_DIR/tuned-*.txt"
echo "[hint] rodar 'python3 compare.py' para tabela comparativa + chart PNG"
