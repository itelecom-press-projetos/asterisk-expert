#!/usr/bin/env bash
# install.sh - instala e configura ngcp-rtpengine em Debian/Ubuntu
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: execute como root." >&2
  exit 1
fi

echo "[1/5] Instalando ngcp-rtpengine via apt..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y \
  ngcp-rtpengine-daemon \
  ngcp-rtpengine-kernel-dkms \
  ngcp-rtpengine-iptables

echo "[2/5] Copiando configuração..."
install -m 0640 -o root -g rtpengine \
  "$(dirname "$0")/rtpengine.conf" \
  /etc/rtpengine/rtpengine.conf

echo "[3/5] Carregando módulo de kernel xt_RTPENGINE..."
modprobe xt_RTPENGINE
echo "xt_RTPENGINE" > /etc/modules-load.d/rtpengine.conf

echo "[4/5] Habilitando e iniciando serviço..."
systemctl enable ngcp-rtpengine-daemon
systemctl restart ngcp-rtpengine-daemon

echo "[5/5] Verificando saúde..."
sleep 2
systemctl status ngcp-rtpengine-daemon --no-pager | head -15

echo
echo "[OK] RTPEngine instalado."
echo "Teste o ng-protocol com:"
echo "  echo 'd:3:pingd1:1e' | nc -uw1 127.0.0.1 2223"
