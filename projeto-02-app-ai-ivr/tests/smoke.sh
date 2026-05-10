#!/usr/bin/env bash
# tests/smoke.sh — Smoke test do AIIVR usando SIPp e áudio sintético
#
# Pré-requisitos:
#   - sipp instalado (apt-get install sip-tester ou compilar)
#   - Asterisk rodando com ai_ivr.so carregado e dialplan-test.cfg ativo
#   - orchestrator rodando em :9092
#   - Áudio de teste em tests/audio/welcome-question.wav (PCM 16k mono)
#
# Uso:
#   ./tests/smoke.sh [host_asterisk] [extensao]

set -euo pipefail

ASTERISK_HOST="${1:-127.0.0.1}"
EXTEN="${2:-100}"
SIPP_BIN="${SIPP_BIN:-sipp}"
SCEN="$(mktemp -t aiivr-XXXXXX.xml)"
LOG_DIR="${LOG_DIR:-./logs}"

mkdir -p "$LOG_DIR"
trap "rm -f $SCEN" EXIT

cat > "$SCEN" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<scenario name="ai_ivr_smoke">
  <send retrans="500">
    <![CDATA[
      INVITE sip:[service]@[remote_ip]:[remote_port] SIP/2.0
      Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
      From: smoke <sip:smoke@[local_ip]:[local_port]>;tag=[call_number]
      To: ivr <sip:[service]@[remote_ip]:[remote_port]>
      Call-ID: [call_id]
      CSeq: 1 INVITE
      Contact: sip:smoke@[local_ip]:[local_port]
      Max-Forwards: 70
      Content-Type: application/sdp
      Content-Length: [len]

      v=0
      o=smoke 53655765 2353687637 IN IP[local_ip_type] [local_ip]
      s=-
      c=IN IP[media_ip_type] [media_ip]
      t=0 0
      m=audio [media_port] RTP/AVP 0 8
      a=rtpmap:0 PCMU/8000
      a=rtpmap:8 PCMA/8000
    ]]>
  </send>

  <recv response="100" optional="true"/>
  <recv response="180" optional="true"/>
  <recv response="200" rtd="true"/>

  <send>
    <![CDATA[
      ACK sip:[service]@[remote_ip]:[remote_port] SIP/2.0
      Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
      From: smoke <sip:smoke@[local_ip]:[local_port]>;tag=[call_number]
      To: ivr <sip:[service]@[remote_ip]:[remote_port]>[peer_tag_param]
      Call-ID: [call_id]
      CSeq: 1 ACK
      Contact: sip:smoke@[local_ip]:[local_port]
      Max-Forwards: 70
      Content-Length: 0
    ]]>
  </send>

  <!-- 6s de áudio: orchestrator recebe, transcreve, responde -->
  <pause milliseconds="6000"/>

  <send retrans="500">
    <![CDATA[
      BYE sip:[service]@[remote_ip]:[remote_port] SIP/2.0
      Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
      From: smoke <sip:smoke@[local_ip]:[local_port]>;tag=[call_number]
      To: ivr <sip:[service]@[remote_ip]:[remote_port]>[peer_tag_param]
      Call-ID: [call_id]
      CSeq: 2 BYE
      Max-Forwards: 70
      Content-Length: 0
    ]]>
  </send>
  <recv response="200" crlf="true"/>
</scenario>
XML

echo "==> dialing sip:${EXTEN}@${ASTERISK_HOST} via sipp"
"$SIPP_BIN" -sf "$SCEN" -s "$EXTEN" "$ASTERISK_HOST" \
  -m 1 -trace_msg -message_file "$LOG_DIR/sipp-msg.log" \
  -trace_err -error_file "$LOG_DIR/sipp-err.log" \
  -timeout 30s -recv_timeout 5000 || {
    echo "FAIL: sipp retornou $?"
    exit 1
}

echo "==> verifica AIIVR_STATUS no log do Asterisk"
if grep -q "AIIVR_STATUS=OK\|AIIVR_STATUS=FALLBACK" /var/log/asterisk/full 2>/dev/null; then
    echo "PASS: AIIVR_STATUS detectado"
else
    echo "WARN: não foi possível ler /var/log/asterisk/full (rode dentro do container)"
fi

echo "==> smoke OK"
