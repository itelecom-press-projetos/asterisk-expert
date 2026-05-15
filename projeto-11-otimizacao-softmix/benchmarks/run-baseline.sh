#!/usr/bin/env bash
# run-baseline.sh
#
# Sobe Asterisk com confbridge-baseline.conf, dispara 50 chamadas SIPp
# (10 por sala em 5 salas) e mede CPU/MEM do PID asterisk via pidstat
# por 60s. Saida: benchmarks/results/baseline-pidstat.txt
#
# Pressuposto: docker-compose ja foi up'd e os volumes etc/ apontam
# para confbridge-baseline.conf. Para forcar baseline, alterar o symlink:
#   ln -sf confbridge-baseline.conf etc/confbridge.conf
#
# Uso:
#   ./run-baseline.sh [TARGET_HOST] [NUM_ROOMS] [PARTS_PER_ROOM]

set -euo pipefail

TARGET="${1:-127.0.0.1}"
ROOMS="${2:-5}"
PARTS_PER_ROOM="${3:-10}"
DUR="${DUR:-60}"
START_ROOM="${START_ROOM:-7000}"
SCENARIO="$(dirname "$0")/sipp-conf-stress.xml"
RESULTS_DIR="$(dirname "$0")/results"

mkdir -p "$RESULTS_DIR"

echo "[*] baseline: $ROOMS salas x $PARTS_PER_ROOM partic = $((ROOMS*PARTS_PER_ROOM)) chamadas"
echo "[*] target=$TARGET duracao=${DUR}s"

# Aplicar config baseline
if [ -f "$(dirname "$0")/../etc/confbridge.conf" ]; then
    rm -f "$(dirname "$0")/../etc/confbridge.conf"
fi
ln -sf confbridge-baseline.conf "$(dirname "$0")/../etc/confbridge.conf"

# Reload do Asterisk (assumindo docker-compose)
docker compose exec -T asterisk asterisk -rx 'module reload app_confbridge.so' \
    || echo "[warn] reload falhou — Asterisk pode nao estar rodando ainda"

sleep 2

# Descobre PID do Asterisk dentro do container
ASTPID=$(docker compose exec -T asterisk pgrep -f /usr/sbin/asterisk | head -1 | tr -d '\r')
if [ -z "$ASTPID" ]; then
    echo "[fatal] PID do Asterisk nao encontrado no container" >&2
    exit 1
fi
echo "[*] Asterisk PID=$ASTPID"

# Inicia coletor pidstat em background
docker compose exec -T asterisk pidstat -u -r -p "$ASTPID" 1 "$DUR" \
    > "$RESULTS_DIR/baseline-pidstat.txt" &
PIDSTAT_BG=$!

# Snapshot estado inicial
docker compose exec -T asterisk asterisk -rx 'core show channels count' \
    > "$RESULTS_DIR/baseline-ast-start.txt"
docker compose exec -T asterisk asterisk -rx 'confbridge show profile bridge default' \
    >> "$RESULTS_DIR/baseline-ast-start.txt"

# Dispara SIPp — uma instancia por sala
echo "[*] disparando $ROOMS instancias SIPp..."
SIPP_PIDS=()
for room in $(seq 0 $((ROOMS-1))); do
    DEST=$((START_ROOM + room))
    docker compose exec -T sipp sipp -sf "/scenarios/sipp-conf-stress.xml" \
        -s "$DEST" \
        -d "$((DUR*1000))" \
        -l "$PARTS_PER_ROOM" \
        -m "$PARTS_PER_ROOM" \
        -r 5 -rp 1000 \
        -trace_err -error_file "/results/sipp-baseline-${DEST}-err.log" \
        "$TARGET":5060 > "$RESULTS_DIR/sipp-baseline-${DEST}.log" 2>&1 &
    SIPP_PIDS+=($!)
done

# Aguarda coleta pidstat
wait "$PIDSTAT_BG"

# Snapshot estado final
docker compose exec -T asterisk asterisk -rx 'core show channels count' \
    > "$RESULTS_DIR/baseline-ast-end.txt"
docker compose exec -T asterisk asterisk -rx 'bridge show all' \
    >> "$RESULTS_DIR/baseline-ast-end.txt"

# Aguarda SIPp terminar (BYE limpo)
for p in "${SIPP_PIDS[@]}"; do
    wait "$p" || true
done

echo "[ok] baseline coletado em $RESULTS_DIR/baseline-*.txt"
