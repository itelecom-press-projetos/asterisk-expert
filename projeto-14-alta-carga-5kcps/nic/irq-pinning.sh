#!/usr/bin/env bash
# irq-pinning.sh
# Distribui IRQs da NIC entre CPUs do MESMO socket NUMA onde a NIC está plugada.
# Inspirado em set_irq_affinity.sh (Intel ixgbe/i40e).
#
# Uso:  sudo ./irq-pinning.sh eth0
#
# O que faz:
#   1. Detecta o nó NUMA da NIC (lê /sys/class/net/<iface>/device/numa_node).
#   2. Lista CPUs daquele nó (lscpu).
#   3. Mapeia cada IRQ da NIC em uma CPU dedicada (round-robin no socket).
#   4. Desabilita irqbalance (conflita com pinning manual).

set -euo pipefail

IFACE="${1:-eth0}"

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: execute como root." >&2
  exit 1
fi

if [[ ! -e "/sys/class/net/$IFACE" ]]; then
  echo "ERRO: interface $IFACE não existe." >&2
  exit 1
fi

# 1. NUMA node da NIC
NUMA_NODE=$(cat "/sys/class/net/$IFACE/device/numa_node" 2>/dev/null || echo -1)
if [[ "$NUMA_NODE" == "-1" ]]; then
  echo "AVISO: NIC sem NUMA node definido; usando node 0."
  NUMA_NODE=0
fi
echo "[*] NIC $IFACE => NUMA node $NUMA_NODE"

# 2. CPUs do nó
CPUS=$(lscpu -p=CPU,NODE | awk -F, -v n="$NUMA_NODE" '!/^#/ && $2==n {print $1}')
CPU_ARR=($CPUS)
NCPU=${#CPU_ARR[@]}
echo "[*] CPUs disponíveis (${NCPU}): ${CPU_ARR[*]}"

# 3. IRQs da NIC
IRQS=$(grep -E "^\s*[0-9]+:.*$IFACE" /proc/interrupts | awk -F: '{print $1}' | tr -d ' ')
IRQ_ARR=($IRQS)
NIRQ=${#IRQ_ARR[@]}

if [[ $NIRQ -eq 0 ]]; then
  echo "ERRO: nenhuma IRQ encontrada para $IFACE." >&2
  exit 1
fi
echo "[*] IRQs (${NIRQ}): ${IRQ_ARR[*]}"

# 4. Desabilita irqbalance
if systemctl is-active --quiet irqbalance; then
  echo "[*] Desabilitando irqbalance..."
  systemctl stop irqbalance
  systemctl disable irqbalance
fi

# 5. Pinning round-robin
i=0
for irq in "${IRQ_ARR[@]}"; do
  cpu=${CPU_ARR[$((i % NCPU))]}
  mask=$(printf '%x' $((1 << cpu)))
  echo "$mask" > "/proc/irq/$irq/smp_affinity"
  printf "  IRQ %3s -> CPU %2s (mask=0x%s)\n" "$irq" "$cpu" "$mask"
  i=$((i + 1))
done

echo "[OK] IRQ pinning aplicado."
echo "Verifique com: watch -n1 'cat /proc/interrupts | grep $IFACE'"
