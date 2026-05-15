#!/usr/bin/env python3
"""compare.py — Le pidstat outputs de baseline e tuned, gera tabela markdown
+ chart matplotlib comparando CPU%, RSS, e mostra a reducao de cada metrica.

Uso:
    python3 compare.py [results_dir]

Espera arquivos:
    results_dir/baseline-pidstat.txt
    results_dir/tuned-pidstat.txt

Saida:
    results_dir/comparison.md   — tabela markdown
    results_dir/comparison.png  — bar chart (se matplotlib instalado)
"""
import os
import re
import sys
import statistics
from pathlib import Path

PIDSTAT_HEADER_RE = re.compile(r"^\s*Time\b|^\s*#")
DATA_LINE_RE = re.compile(r"^\s*\d")


def parse_pidstat(path):
    """Le pidstat -u -r output, retorna dict com series cpu, rss, vsz."""
    cpu, rss, vsz = [], [], []
    if not os.path.exists(path):
        print(f"[warn] {path} nao encontrado", file=sys.stderr)
        return {"cpu": cpu, "rss": rss, "vsz": vsz}

    with open(path) as f:
        for line in f:
            if not DATA_LINE_RE.match(line):
                continue
            parts = line.split()
            # pidstat -u -r: Time UID PID %usr %system %guest %CPU CPU Command
            #                ... ou linha de -r: Time UID PID minflt/s majflt/s VSZ RSS %MEM
            try:
                if "%" in line and len(parts) >= 8:
                    val = float(parts[6]) if parts[6].replace(".", "").isdigit() else None
                    if val is not None and val < 800:
                        cpu.append(val)
                if len(parts) >= 7:
                    try:
                        rss_kb = int(parts[-3])
                        if rss_kb > 1000:
                            rss.append(rss_kb / 1024.0)  # MB
                    except ValueError:
                        pass
            except (ValueError, IndexError):
                continue
    return {"cpu": cpu, "rss": rss, "vsz": vsz}


def stats(series):
    if not series:
        return {"avg": 0.0, "max": 0.0, "p95": 0.0, "n": 0}
    n = len(series)
    avg = statistics.mean(series)
    p95 = sorted(series)[max(0, int(n * 0.95) - 1)]
    return {"avg": avg, "max": max(series), "p95": p95, "n": n}


def render_markdown(baseline, tuned, outpath):
    bcpu, tcpu = stats(baseline["cpu"]), stats(tuned["cpu"])
    brss, trss = stats(baseline["rss"]), stats(tuned["rss"])

    def delta(b, t):
        if b == 0:
            return "n/a"
        return f"{(t-b)/b*100:+.1f}%"

    md = [
        "# Comparacao Baseline vs Tuned — Projeto 11",
        "",
        "| Metrica            | Baseline | Tuned    | Delta    |",
        "|--------------------|----------|----------|----------|",
        f"| CPU%% avg         | {bcpu['avg']:>7.2f} | {tcpu['avg']:>7.2f} | {delta(bcpu['avg'], tcpu['avg'])} |",
        f"| CPU%% p95         | {bcpu['p95']:>7.2f} | {tcpu['p95']:>7.2f} | {delta(bcpu['p95'], tcpu['p95'])} |",
        f"| CPU%% max         | {bcpu['max']:>7.2f} | {tcpu['max']:>7.2f} | {delta(bcpu['max'], tcpu['max'])} |",
        f"| RSS MB avg        | {brss['avg']:>7.1f} | {trss['avg']:>7.1f} | {delta(brss['avg'], trss['avg'])} |",
        f"| Amostras coletadas| {bcpu['n']:>7d} | {tcpu['n']:>7d} | --       |",
        "",
        "## Interpretacao",
        "",
        "- Reducao em CPU%% avg vem principalmente de `internal_sample_rate=8000`.",
        "- Se delta < -25%, tuning entregou. Se < -10%, validar que `talker_detection=no`.",
        "- RSS deve mudar pouco (mixing nao aloca por canal).",
    ]
    Path(outpath).write_text("\n".join(md))
    print(f"[ok] markdown -> {outpath}")


def render_chart(baseline, tuned, outpath):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("[warn] matplotlib nao instalado — chart pulado")
        return

    fig, ax = plt.subplots(figsize=(9, 5))
    if baseline["cpu"]:
        ax.plot(baseline["cpu"], label="baseline CPU%%", color="#cc4444")
    if tuned["cpu"]:
        ax.plot(tuned["cpu"], label="tuned CPU%%", color="#44aa66")
    ax.set_xlabel("amostra (s)")
    ax.set_ylabel("CPU %%")
    ax.set_title("Projeto 11 — softmix tuning: CPU%% ao longo de 60s")
    ax.legend()
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(outpath, dpi=120)
    print(f"[ok] chart    -> {outpath}")


def main():
    results_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "results")
    baseline = parse_pidstat(results_dir / "baseline-pidstat.txt")
    tuned = parse_pidstat(results_dir / "tuned-pidstat.txt")
    render_markdown(baseline, tuned, results_dir / "comparison.md")
    render_chart(baseline, tuned, results_dir / "comparison.png")


if __name__ == "__main__":
    main()
