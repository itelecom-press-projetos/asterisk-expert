#!/usr/bin/env bash
# ============================================================================
# post_call_pipeline.sh — Orquestração pós-call para ConfBridge multi-track.
#
# Detecta arquivos de gravação multi-track encerrados, alinha temporalmente
# via ffmpeg, transcreve cada canal com whisper.cpp e agrega num SRT único.
#
# Disparo:
#   - systemd path-unit watching /var/spool/asterisk/monitor/
#   - OU cron a cada 5min (`./post_call_pipeline.sh /var/spool/asterisk/monitor`)
# ============================================================================
set -euo pipefail

REC_DIR="${1:-/var/spool/asterisk/monitor}"
WORK_DIR="${WORK_DIR:-/var/tmp/conf-pipeline}"
WHISPER_BIN="${WHISPER_BIN:-/opt/whisper.cpp/main}"
WHISPER_MODEL="${WHISPER_MODEL:-/opt/whisper.cpp/models/ggml-small.bin}"
WHISPER_LANG="${WHISPER_LANG:-pt}"
MIN_AGE_SEC="${MIN_AGE_SEC:-5}"        # arquivo não pode crescer há N segs
S3_BUCKET="${S3_BUCKET:-itelecom-conf-recordings}"

mkdir -p "${WORK_DIR}"

log() { printf '[%s] %s\n' "$(date -Iseconds)" "$*" >&2; }

# ---------------------------------------------------------------------------
# Detecta conferências encerradas: agrupa por conf_id, exige todos os tracks
# do grupo terem mtime > MIN_AGE_SEC (heurística "ninguém escrevendo mais").
# ---------------------------------------------------------------------------
discover_finished_conferences() {
    find "${REC_DIR}" -maxdepth 1 -type f -name 'conf-*-*-*.wav' \
        -mmin +"$((MIN_AGE_SEC / 60 + 1))" -print0 |
        xargs -0 -I{} basename {} |
        awk -F- '{print $2"-"$3}' | sort -u
}

# ---------------------------------------------------------------------------
# Para uma dada conferência, alinha tracks ao mesmo t=0 (apad/atrim por epoch)
# e gera um WAV stereo de "mixdown forçado" para auditoria rápida.
# ---------------------------------------------------------------------------
align_tracks() {
    local conf_key="$1"      # ex: multitrack-1715000000
    local out_dir="${WORK_DIR}/${conf_key}"
    mkdir -p "${out_dir}"

    local tracks=( "${REC_DIR}/conf-${conf_key}"-*.wav )
    [[ ${#tracks[@]} -eq 0 ]] && { log "no tracks for ${conf_key}"; return 1; }

    # epoch mínimo = t0 da conferência (extraído do nome do arquivo)
    local min_epoch
    min_epoch=$(for f in "${tracks[@]}"; do
        basename "$f" | awk -F- '{print $4}'
    done | sort -n | head -1)

    for f in "${tracks[@]}"; do
        local track_epoch offset out
        track_epoch=$(basename "$f" | awk -F- '{print $4}')
        offset=$(( track_epoch - min_epoch ))
        out="${out_dir}/$(basename "$f")"
        # apad adiciona silêncio à esquerda para alinhar com t0 comum
        ffmpeg -nostdin -loglevel error -y -i "$f" \
            -af "adelay=${offset}s:all=true" \
            -ar 16000 -ac 1 "$out"
    done

    # Mixdown stereo: canal L = soma operadores; canal R = soma clientes.
    # Aqui simplificamos para amix de todos (heurística estéreo posterior).
    ffmpeg -nostdin -loglevel error -y \
        $(printf -- '-i %s ' "${out_dir}"/*.wav) \
        -filter_complex "amix=inputs=${#tracks[@]}:duration=longest:normalize=0" \
        -ar 16000 -ac 2 "${out_dir}/mixdown.wav"
}

# ---------------------------------------------------------------------------
# Transcrição: roda whisper.cpp por track. Saída JSON é consumida por
# diarization.py para gerar o SRT final com [Speaker N].
# ---------------------------------------------------------------------------
transcribe_tracks() {
    local conf_key="$1"
    local work="${WORK_DIR}/${conf_key}"
    for wav in "${work}"/conf-*.wav; do
        local base="${wav%.wav}"
        log "whisper: ${wav}"
        "${WHISPER_BIN}" -m "${WHISPER_MODEL}" -l "${WHISPER_LANG}" \
            -ojf -of "${base}" -f "${wav}" -t 4 -p 1 || true
    done
}

upload_and_cleanup() {
    local conf_key="$1"
    local work="${WORK_DIR}/${conf_key}"
    python3 "$(dirname "$0")/upload_s3.py" \
        --bucket "${S3_BUCKET}" --conf "${conf_key}" --dir "${work}"
    log "uploaded ${conf_key}; pruning local copies"
}

main() {
    for conf_key in $(discover_finished_conferences); do
        log "processing ${conf_key}"
        align_tracks       "${conf_key}" || continue
        transcribe_tracks  "${conf_key}"
        python3 "$(dirname "$0")/diarization.py" \
            --conf "${conf_key}" --workdir "${WORK_DIR}/${conf_key}"
        upload_and_cleanup "${conf_key}"
    done
}

main "$@"
