#!/usr/bin/env bash
# perf-collect.sh
#
# Roda `perf stat -d` no PID do Asterisk por <DUR> segundos.
# Coleta counters de CPU (instructions, cycles, cache-miss, branches) que
# explicam *qualitativamente* o que muda entre baseline e tuned:
#
#   - tuned tem menos `instructions` (menos samples processados)
#   - tuned tem menor cache-miss rate (sample rate menor cabe melhor em L1/L2)
#   - tuned tem branch-misses similar (mesmo codigo, menos iteracoes)
#
# Uso:
#   sudo ./perf-collect.sh [LABEL] [DURATION]
#   sudo ./perf-collect.sh baseline 60
#   sudo ./perf-collect.sh tuned    60

set -euo pipefail

LABEL="${1:-baseline}"
DUR="${2:-60}"
OUT_DIR="$(dirname "$0")/../benchmarks/results"
mkdir -p "$OUT_DIR"

# Habilita symbol resolution para perf — necessario para call-graph completo
sudo sysctl -w kernel.kptr_restrict=0 >/dev/null
sudo sysctl -w kernel.perf_event_paranoid=-1 >/dev/null

ASTPID=$(pgrep -f '/usr/sbin/asterisk' | head -1 || true)
if [ -z "$ASTPID" ]; then
    echo "[fatal] Asterisk nao esta rodando" >&2
    exit 1
fi

echo "[*] perf stat -d em PID=$ASTPID por ${DUR}s (label=$LABEL)"

# perf stat -d (-d = detailed: inclui L1-dcache, LLC, etc)
sudo perf stat -d -p "$ASTPID" -o "$OUT_DIR/perf-stat-${LABEL}.txt" -- sleep "$DUR"

echo "[ok] perf stat output -> $OUT_DIR/perf-stat-${LABEL}.txt"

# Em paralelo, captura perf record para flame graph (opcional)
if [ "${WITH_FLAMEGRAPH:-0}" = "1" ]; then
    echo "[*] perf record para flame graph..."
    sudo perf record -F 99 -g --call-graph dwarf \
         -p "$ASTPID" -o "$OUT_DIR/perf-${LABEL}.data" -- sleep "$DUR"
    echo "[ok] perf.data -> $OUT_DIR/perf-${LABEL}.data"
    echo "    gerar flame graph:"
    echo "    sudo perf script -i $OUT_DIR/perf-${LABEL}.data | \\"
    echo "      /opt/FlameGraph/stackcollapse-perf.pl | \\"
    echo "      /opt/FlameGraph/flamegraph.pl > $OUT_DIR/perf-${LABEL}.svg"
fi

echo ""
echo "== resumo perf stat =="
grep -E '(insn per cycle|instructions|cache-misses|task-clock|page-faults)' \
    "$OUT_DIR/perf-stat-${LABEL}.txt" || true
