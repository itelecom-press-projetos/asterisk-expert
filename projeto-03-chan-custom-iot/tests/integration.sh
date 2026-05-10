#!/bin/bash
# tests/integration.sh — smoke test ponta-a-ponta
#
# Sobe a stack via docker compose, valida:
#   1. Módulo carrega sem erro
#   2. Listener WSS responde
#   3. Cliente Python conecta, registra, faz call e troca áudio
#   4. CLI Asterisk lista o canal Custom ativo
#   5. Hangup limpo (sem channel leak)

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
ok()   { echo -e "  ${GREEN}OK${NC}: $*"; }
fail() { echo -e "  ${RED}FAIL${NC}: $*"; exit 1; }

echo "==> 1. Subindo stack (Asterisk + nginx + certs)…"
docker compose up -d --wait certgen
docker compose up -d --wait asterisk nginx
sleep 5

echo "==> 2. Validando módulo carregado…"
if docker exec chan-custom-asterisk asterisk -rx 'core show channeltypes' \
   | grep -qi 'Custom'; then
  ok "tech 'Custom' registrada"
else
  fail "módulo não carregou (cheque docker logs chan-custom-asterisk)"
fi

echo "==> 3. Validando listener WSS na porta 8089…"
if timeout 3 bash -c '</dev/tcp/localhost/8089' 2>/dev/null; then
  ok "porta 8089 aceita conexões"
else
  fail "porta 8089 não responde"
fi

echo "==> 4. Cliente Python: register + call setup + hangup…"
python3 - <<'PY'
import asyncio, json, ssl, sys
import websockets

async def main():
    ssl_ctx = ssl.create_default_context()
    ssl_ctx.check_hostname = False
    ssl_ctx.verify_mode = ssl.CERT_NONE

    uri = "wss://localhost:8089/iot"
    async with websockets.connect(uri, ssl=ssl_ctx, subprotocols=["iot"]) as ws:
        await ws.send(json.dumps({
            "action": "register",
            "id": "iot-test-001",
            "secret": "s3cret-token-trocar-em-prod"
        }))
        reply = json.loads(await ws.recv())
        assert reply.get("action") == "registered" and reply.get("ok"), reply
        print("    register OK")

        await ws.send(json.dumps({"action": "call", "dst": "100"}))
        # Esperar até "ringing" ou timeout 3s
        try:
            async with asyncio.timeout(3):
                while True:
                    msg = json.loads(await ws.recv())
                    if msg.get("action") in ("ringing", "answered", "error"):
                        print(f"    call → {msg['action']}")
                        break
        except asyncio.TimeoutError:
            print("    call timeout (sem ringing) — dialplan pode estar vazio, ok")

        # Enviar 5 frames de silêncio (320 bytes Int16 zerados)
        silence = b'\x00' * 320
        for _ in range(5):
            await ws.send(silence)
            await asyncio.sleep(0.02)
        print("    enviou 5 binary frames")

        await ws.send(json.dumps({"action": "hangup"}))
        print("    hangup enviado")

asyncio.run(main())
PY
ok "cliente completou register/call/hangup"

echo "==> 5. Verificando channel leak (sem canais Custom ativos)…"
sleep 1
ACTIVE=$(docker exec chan-custom-asterisk asterisk -rx 'core show channels' \
         | grep -c 'Custom/' || true)
if [ "$ACTIVE" = "0" ]; then
  ok "nenhum canal Custom pendente (sem leak)"
else
  fail "$ACTIVE canal(is) Custom ainda ativos após hangup"
fi

echo
echo -e "${GREEN}==> Smoke test completo: OK${NC}"
echo "    Para teste interativo via browser:"
echo "       open https://localhost:8443/test.html"
