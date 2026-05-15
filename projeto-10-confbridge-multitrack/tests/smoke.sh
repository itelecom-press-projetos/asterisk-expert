#!/usr/bin/env bash
# ============================================================================
# tests/smoke.sh — Smoke test do projeto-10.
#
# Cenário:
#   1. Sobe o docker-compose (asterisk + minio + post-pipeline).
#   2. Lança 3 SIPp UACs (conf-1, conf-2, conf-3), todos discam 9000 com PIN.
#   3. Cada UAC injeta áudio diferente por ~10 segundos, depois sai.
#   4. Aguarda fechamento da conferência + post-pipeline.
#   5. Verifica: 3 wavs por canal + 1 mixdown.wav + 1 SRT final no MinIO.
# ============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

# ---- Sobe stack -----------------------------------------------------------
log "starting docker-compose stack..."
docker compose up -d asterisk minio
sleep 8
docker compose up -d minio-bootstrap
sleep 3
docker compose up -d post-pipeline
sleep 2

# ---- Lança 3 SIPp UACs ----------------------------------------------------
SIPP_IMG="ctaloi/sipp:latest"
ASTERISK_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' conf-asterisk)
log "asterisk IP = ${ASTERISK_IP}"

for u in conf-1 conf-2 conf-3; do
    log "launching SIPp UAC ${u}"
    docker run -d --rm --network projeto-10-confbridge-multitrack_conf-net \
        --name "sipp-${u}" \
        -v "$(pwd)/tests:/scenarios:ro" \
        "${SIPP_IMG}" \
        -sf /scenarios/sipp-conf-participant.xml \
        -s 9000 -m 1 \
        -au "${u}" -ap test-1234 \
        -d 10000 \
        "${ASTERISK_IP}:5060" >/dev/null
done

log "conference running — waiting 25s..."
sleep 25

# ---- Pós-processamento ---------------------------------------------------
log "waiting for post-pipeline (60s)..."
sleep 60

# ---- Verifica gravações no container Asterisk -----------------------------
log "checking multi-track files in asterisk container..."
TRACK_COUNT=$(docker exec conf-asterisk \
    sh -c 'ls /var/spool/asterisk/monitor/conf-multitrack-*.wav 2>/dev/null | wc -l')
[[ "${TRACK_COUNT}" -ge 3 ]] || fail "expected >=3 tracks, got ${TRACK_COUNT}"
log "ok: ${TRACK_COUNT} tracks found"

# ---- Verifica mixdown gerado pelo ConfBridge ------------------------------
MIX_COUNT=$(docker exec conf-asterisk \
    sh -c 'ls /var/spool/asterisk/monitor/conf-multitrack-mix*.wav 2>/dev/null | wc -l')
[[ "${MIX_COUNT}" -ge 1 ]] || fail "expected mixdown wav, got ${MIX_COUNT}"
log "ok: mixdown present"

# ---- Verifica upload no MinIO --------------------------------------------
log "checking S3 (MinIO) upload..."
OBJ_COUNT=$(docker run --rm --network projeto-10-confbridge-multitrack_conf-net \
    -e MC_HOST_local=http://minioadmin:minioadmin@minio:9000 \
    minio/mc:latest ls --recursive local/conf-recordings 2>/dev/null | wc -l)
[[ "${OBJ_COUNT}" -ge 5 ]] || fail "expected >=5 S3 objects, got ${OBJ_COUNT}"
log "ok: ${OBJ_COUNT} objects in MinIO"

# ---- Verifica SRT final ---------------------------------------------------
SRT_COUNT=$(docker run --rm --network projeto-10-confbridge-multitrack_conf-net \
    -e MC_HOST_local=http://minioadmin:minioadmin@minio:9000 \
    minio/mc:latest ls --recursive local/conf-recordings 2>/dev/null | grep -c '\.srt$' || true)
[[ "${SRT_COUNT}" -ge 1 ]] || fail "no SRT generated"
log "ok: ${SRT_COUNT} SRT(s) uploaded"

log "SMOKE TEST PASS"
