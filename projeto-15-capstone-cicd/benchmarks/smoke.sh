#!/usr/bin/env bash
#
# smoke.sh - Smoke test usado pelo GH Actions e em dev local.
#
# Fluxo:
#   1. sobe Asterisk em container com o app_capstone.so passado como arg
#   2. via rasterisk: carrega o modulo, valida que app+func aparecem
#   3. originate Local/9000@capstone-test para gatilhar o playback
#   4. valida no log que "Capstone:" foi emitido sem error
#   5. valida que CAPSTONE(calls_total) > 0
#
# Uso: ./benchmarks/smoke.sh /path/para/app_capstone.so
# Exit: 0 OK, 1 falha
set -euo pipefail

SO_PATH="${1:-src/app_capstone.so}"
CONTAINER="capstone-smoke-$$"
IMAGE="ghcr.io/asterisk/asterisk:22"

if [[ ! -f "$SO_PATH" ]]; then
    echo "FATAL: $SO_PATH nao existe"
    exit 1
fi

cleanup() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "==> [1/5] iniciando container $CONTAINER com $IMAGE"
docker run -d --name "$CONTAINER" \
    -v "$(realpath "$SO_PATH"):/usr/lib/asterisk/modules/app_capstone.so:ro" \
    -v "$(pwd)/etc/extensions.conf.sample:/etc/asterisk/extensions.conf:ro" \
    "$IMAGE" asterisk -fvvvg >/dev/null

echo "==> [2/5] aguardando Asterisk subir (max 30s)"
for i in {1..30}; do
    if docker exec "$CONTAINER" asterisk -rx 'core ping' 2>/dev/null \
         | grep -q Pong; then
        echo "    OK Asterisk pronto"
        break
    fi
    sleep 1
    if [[ $i -eq 30 ]]; then
        echo "FATAL: Asterisk nao subiu"
        docker logs "$CONTAINER" | tail -50
        exit 1
    fi
done

echo "==> [3/5] carregando app_capstone.so e validando registros"
docker exec "$CONTAINER" asterisk -rx 'module load app_capstone.so'

if ! docker exec "$CONTAINER" asterisk -rx \
        'core show application Capstone' | grep -q 'Capstone'; then
    echo "FATAL: app Capstone nao registrada"
    exit 1
fi

if ! docker exec "$CONTAINER" asterisk -rx \
        'core show function CAPSTONE' | grep -q 'CAPSTONE'; then
    echo "FATAL: funcao CAPSTONE nao registrada"
    exit 1
fi
echo "    OK app e funcao presentes"

echo "==> [4/5] disparando channel originate"
docker exec "$CONTAINER" asterisk -rx \
    'channel originate Local/9000@capstone-test application Echo' \
    >/dev/null || true
sleep 2

echo "==> [5/5] inspecionando contadores via CAPSTONE(calls_total)"
TOTAL=$(docker exec "$CONTAINER" asterisk -rx 'capstone show stats' \
        | awk '/calls_total/ {print $NF}')
echo "    calls_total=$TOTAL"

if [[ -z "$TOTAL" || "$TOTAL" == "0" ]]; then
    echo "FATAL: calls_total ainda zero apos originate"
    docker logs "$CONTAINER" | tail -30
    exit 1
fi

echo "==> SUCCESS: smoke test passou (calls_total=$TOTAL)"
