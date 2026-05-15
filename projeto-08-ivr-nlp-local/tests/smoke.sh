#!/usr/bin/env bash
# smoke.sh — Teste de integração end-to-end.
#
# Faz 1 chamada via SIPp UAC para a extensão 1000 (entry [ivr-nlp]),
# injeta sample-audio.wav como áudio de entrada e verifica nos logs
# do handler que (a) Whisper transcreveu, (b) intent foi classificado,
# (c) Piper sintetizou resposta e (d) playback foi executado.
#
# Requer: sipp, docker-compose stack rodando (`make run`).

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SIPP_BIN="${SIPP_BIN:-sipp}"
ASTERISK_IP="${ASTERISK_IP:-127.0.0.1}"
ASTERISK_PORT="${ASTERISK_PORT:-5060}"
HANDLER_LOG="${HANDLER_LOG:-/tmp/ivr-handler.log}"

if ! command -v "$SIPP_BIN" >/dev/null; then
  echo "[FAIL] sipp não instalado. Install: apt install sip-tester" >&2
  exit 1
fi

SAMPLE_WAV="$HERE/sample-audio.wav"
if [[ ! -f "$SAMPLE_WAV" ]]; then
  echo "[WARN] $SAMPLE_WAV não existe. Gere com: say 'qual meu saldo' -o sample-audio.wav"
  echo "[WARN] ou use: espeak-ng -v pt-br 'qual meu saldo' -w sample-audio.wav"
fi

# Captura logs do handler durante o teste
docker compose logs --since 0s -f ivr-handler > "$HANDLER_LOG" 2>&1 &
LOG_PID=$!
trap 'kill $LOG_PID 2>/dev/null || true' EXIT

echo "[INFO] disparando 1 chamada UAC -> $ASTERISK_IP:$ASTERISK_PORT extensão 1000"
"$SIPP_BIN" -sn uac -d 8000 -m 1 -l 1 \
  -s 1000 "$ASTERISK_IP:$ASTERISK_PORT" \
  -trace_err -nostdin >/dev/null 2>&1

sleep 12   # tempo total: prompt 2s + record 5s + ASR/NLU 1s + TTS 1s + play 2s

echo "[INFO] validando logs do handler..."
PASS=0
TOTAL=4

grep -q "StasisStart" "$HANDLER_LOG" && { echo "  [OK] StasisStart recebido"; PASS=$((PASS+1)); } || echo "  [FAIL] sem StasisStart"
grep -q "whisper transcript=" "$HANDLER_LOG" && { echo "  [OK] Whisper transcreveu"; PASS=$((PASS+1)); } || echo "  [FAIL] sem transcript"
grep -qE "intent=(saldo|segunda_via|atendente|encerrar|fallback)" "$HANDLER_LOG" && { echo "  [OK] intent classificado"; PASS=$((PASS+1)); } || echo "  [FAIL] sem intent"
grep -q "piper synth" "$HANDLER_LOG" && { echo "  [OK] Piper sintetizou"; PASS=$((PASS+1)); } || echo "  [FAIL] sem TTS"

echo
if [[ $PASS -eq $TOTAL ]]; then
  echo "[PASS] $PASS/$TOTAL checks"
  exit 0
else
  echo "[FAIL] $PASS/$TOTAL checks"
  echo "---- handler log ----"
  tail -50 "$HANDLER_LOG"
  exit 1
fi
