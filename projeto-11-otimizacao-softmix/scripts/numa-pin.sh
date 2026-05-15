#!/usr/bin/env bash
# numa-pin.sh
#
# Pinning manual do processo Asterisk numa NUMA node especifica.
# Le /sys/devices/system/node para descobrir layout, escolhe a node 0
# e amarra Asterisk aos cores dela via `taskset`.
#
# Util para validar interativamente sem subir systemd. Para producao,
# usar etc/asterisk.service.override (CPUAffinity=).
#
# Uso:
#   sudo ./numa-pin.sh           # pin na node 0
#   sudo ./numa-pin.sh 1         # pin na node 1

set -euo pipefail

NODE="${1:-0}"
NODE_DIR="/sys/devices/system/node/node${NODE}"

if [ ! -d "$NODE_DIR" ]; then
    echo "[fatal] NUMA node ${NODE} nao existe em /sys" >&2
    echo "        layout disponivel:"
    ls -d /sys/devices/system/node/node[0-9]* 2>/dev/null || echo "  (sem NUMA — sistema single-socket)"
    exit 1
fi

# Le cpulist da node (formato: "0-7" ou "0-3,8-11")
CPULIST=$(cat "$NODE_DIR/cpulist")
echo "[*] NUMA node ${NODE} -> CPUs: $CPULIST"

ASTPID=$(pgrep -f '/usr/sbin/asterisk' | head -1 || true)
if [ -z "$ASTPID" ]; then
    echo "[fatal] Asterisk nao esta rodando" >&2
    exit 1
fi

# Mostra affinity atual
echo "[*] affinity atual do PID=$ASTPID:"
taskset -cp "$ASTPID" || true

# Aplica novo affinity
echo "[*] aplicando affinity $CPULIST..."
sudo taskset -cp "$CPULIST" "$ASTPID"

# Valida
echo "[*] affinity nova:"
taskset -cp "$ASTPID"

# Mostra threads do Asterisk e a affinity de cada uma
echo ""
echo "[*] threads do Asterisk (top 10 por TID):"
ls /proc/$ASTPID/task/ | head -10 | while read tid; do
    aff=$(taskset -cp "$tid" 2>/dev/null | awk -F': ' '{print $2}')
    name=$(cat /proc/$ASTPID/task/$tid/comm 2>/dev/null || echo '?')
    printf "  TID=%-7s name=%-20s affinity=%s\n" "$tid" "$name" "$aff"
done

# Lembrete sobre IRQ
echo ""
echo "[hint] para isolar softirq RTP, mover IRQ da NIC para nodes diferentes:"
echo "       cat /proc/interrupts | grep -i eth"
echo "       echo <cpu_mask> > /proc/irq/<N>/smp_affinity"
