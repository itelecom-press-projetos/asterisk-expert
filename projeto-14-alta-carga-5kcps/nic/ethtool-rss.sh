#!/usr/bin/env bash
# ethtool-rss.sh
# Habilita 8 RX queues (RSS), aumenta ring buffer e desliga LRO/GRO para mídia.
#
# Uso:  sudo ./ethtool-rss.sh eth0 [signaling|media]
#   signaling: GRO ligado (agrega TCP/UDP de controle)
#   media:     GRO/LRO desligados (RTP exige timestamp íntegro)

set -euo pipefail

IFACE="${1:-eth0}"
ROLE="${2:-media}"

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: execute como root." >&2
  exit 1
fi

echo "[*] Interface: $IFACE  | role: $ROLE"

# 1. RSS: 8 combined queues (RX/TX). Ajustar conforme num CPUs do socket.
echo "[1/4] RSS: 8 combined queues"
ethtool -L "$IFACE" combined 8 || echo "  (driver pode não suportar -L; OK)"

# 2. Ring buffer maior (default 256-512 é pequeno em 10G+)
echo "[2/4] Ring buffer 4096 RX / 4096 TX"
ethtool -G "$IFACE" rx 4096 tx 4096

# 3. Offloads
if [[ "$ROLE" == "media" ]]; then
  echo "[3/4] Mídia: desabilitando GRO/LRO (RTP intacto)"
  ethtool -K "$IFACE" gro off lro off gso on tso on
else
  echo "[3/4] Signaling: GRO ligado, LRO desligado"
  ethtool -K "$IFACE" gro on lro off gso on tso on
fi

# 4. Coalesce: reduzir interrupt rate em alta carga
echo "[4/4] Interrupt coalescing"
ethtool -C "$IFACE" rx-usecs 50 tx-usecs 50 2>/dev/null || echo "  (driver pode não suportar -C; OK)"

echo "[OK] Configuração aplicada."
echo
echo "Inspecione com:"
echo "  ethtool -l $IFACE     # queues"
echo "  ethtool -g $IFACE     # ring"
echo "  ethtool -k $IFACE     # offloads"
echo "  ethtool -S $IFACE | grep -E 'drop|err'"
