#!/usr/bin/env bash
# apply.sh - aplica o tuning sysctl e valida pontos críticos
set -euo pipefail

CONF="/etc/sysctl.d/99-asterisk-highload.conf"
SRC="$(dirname "$0")/99-asterisk-highload.conf"

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: execute como root (sudo)." >&2
  exit 1
fi

echo "[1/3] Copiando $SRC -> $CONF"
install -m 0644 "$SRC" "$CONF"

echo "[2/3] Aplicando sysctl..."
sysctl -p "$CONF"

echo "[3/3] Validando parâmetros críticos..."
for k in \
  net.core.rmem_max \
  net.core.wmem_max \
  net.core.netdev_max_backlog \
  net.core.somaxconn \
  net.netfilter.nf_conntrack_max \
  net.ipv4.ip_local_port_range; do
  printf "  %-40s = %s\n" "$k" "$(sysctl -n "$k")"
done

echo
echo "OK. Para monitorar conntrack em runtime:"
echo "  watch -n1 'sysctl net.netfilter.nf_conntrack_count'"
