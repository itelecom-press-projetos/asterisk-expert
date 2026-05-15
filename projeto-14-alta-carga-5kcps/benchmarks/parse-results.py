#!/usr/bin/env python3
"""parse-results.py — sumariza CSVs do SIPp e gera tabela markdown.

Uso:
    python3 parse-results.py <stat.csv> [errors.log]

Lê o CSV do `-trace_stat` (formato `;` separado), calcula p50/p95/p99 da
coluna ResponseTime1 e produz uma tabela com os alvos definidos no cap-39:
failure < 0,1 %, p99 SDP < 200 ms, NoAnswer < 5 %.
"""
from __future__ import annotations
import csv
import os
import re
import sys
from statistics import median


TARGETS = {
    "failure_rate_pct": 0.1,
    "p99_response_ms": 200.0,
    "noanswer_rate_pct": 5.0,
}


def percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    s = sorted(values)
    k = max(0, min(len(s) - 1, int(round(pct / 100.0 * (len(s) - 1)))))
    return s[k]


def parse_stat(path: str) -> dict:
    """SIPp -trace_stat: campos importantes — CurrentCall, CallRate,
    SuccessfulCall, FailedCall, ResponseTime1."""
    total, ok, failed, no_answer = 0, 0, 0, 0
    rts: list[float] = []
    with open(path, newline="") as f:
        reader = csv.DictReader(f, delimiter=";")
        for row in reader:
            try:
                total = max(total, int(row.get("IncomingCall(C)", 0) or row.get("OutgoingCall(C)", 0) or 0))
                ok = max(ok, int(row.get("SuccessfulCall(C)", 0) or 0))
                failed = max(failed, int(row.get("FailedCall(C)", 0) or 0))
                rt = row.get("ResponseTime1(P)", "")
                if rt and rt.replace(".", "").isdigit():
                    rts.append(float(rt))
            except (KeyError, ValueError):
                continue
    return {
        "total": total or (ok + failed),
        "ok": ok,
        "failed": failed,
        "rts": rts,
    }


def parse_errors(path: str) -> dict:
    """Conta tipos de erro no _errors.log do SIPp."""
    counters = {"NoAnswer": 0, "Timeout": 0, "4xx": 0, "5xx": 0, "Other": 0}
    if not os.path.exists(path):
        return counters
    pat_4xx = re.compile(r"\s4\d\d\s")
    pat_5xx = re.compile(r"\s5\d\d\s")
    with open(path) as f:
        for line in f:
            if "no answer" in line.lower() or "408" in line:
                counters["NoAnswer"] += 1
            elif "timeout" in line.lower():
                counters["Timeout"] += 1
            elif pat_4xx.search(line):
                counters["4xx"] += 1
            elif pat_5xx.search(line):
                counters["5xx"] += 1
            else:
                counters["Other"] += 1
    return counters


def verdict(value: float, target: float, smaller_is_better: bool = True) -> str:
    ok = value <= target if smaller_is_better else value >= target
    return "PASS" if ok else "FAIL"


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    stat_csv = sys.argv[1]
    err_log = sys.argv[2] if len(sys.argv) > 2 else stat_csv.replace("_stat.csv", "_errors.log")

    s = parse_stat(stat_csv)
    e = parse_errors(err_log)

    total = max(s["total"], 1)
    failure_rate = 100.0 * s["failed"] / total
    no_answer_rate = 100.0 * e["NoAnswer"] / total
    p50 = median(s["rts"]) if s["rts"] else 0.0
    p95 = percentile(s["rts"], 95)
    p99 = percentile(s["rts"], 99)

    print("# Resultado do Bench — Projeto 14 (5k CPS)\n")
    print(f"- Total de chamadas: **{total}**")
    print(f"- OK: {s['ok']} | Failed: {s['failed']} | NoAnswer: {e['NoAnswer']}\n")
    print("| Métrica              | Valor          | Alvo            | Status |")
    print("|----------------------|----------------|-----------------|--------|")
    print(f"| Failure rate         | {failure_rate:6.3f} %      | < {TARGETS['failure_rate_pct']} %        | {verdict(failure_rate, TARGETS['failure_rate_pct'])} |")
    print(f"| NoAnswer rate        | {no_answer_rate:6.3f} %      | < {TARGETS['noanswer_rate_pct']} %        | {verdict(no_answer_rate, TARGETS['noanswer_rate_pct'])} |")
    print(f"| ResponseTime p50     | {p50:6.1f} ms     | —               | —      |")
    print(f"| ResponseTime p95     | {p95:6.1f} ms     | —               | —      |")
    print(f"| ResponseTime p99 SDP | {p99:6.1f} ms     | < {TARGETS['p99_response_ms']} ms       | {verdict(p99, TARGETS['p99_response_ms'])} |")
    print()
    print("## Distribuição de erros")
    for k, v in e.items():
        print(f"- {k}: {v}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
