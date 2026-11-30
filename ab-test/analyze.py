#!/usr/bin/env python3
"""Summarise the A/B results directory into markdown tables (printed to stdout)."""
import csv, os, re, sys

R = sys.argv[1]
SCEN = [("p1_peek", "p1 peek (read by key)"), ("p2_upsert", "p2 upsert"), ("p5_altkey", "p5 alt-key read, locked"),
        ("p4_scan", "p4 scan (100 rows)"), ("mix12_max", "mix12, unthrottled"), ("mix12_paced", "mix12, 2000 ops/s")]


def rows(tag):
    p = f"{R}/{tag}.csv"
    if not os.path.exists(p):
        return None
    return {r["pattern"]: r for r in csv.DictReader(open(p))}


def status(tag):
    d = {}
    try:
        b = dict(l.split("\t") for l in open(f"{R}/status/{tag}.before").read().split("\n") if l)
        a = dict(l.split("\t") for l in open(f"{R}/status/{tag}.after").read().split("\n") if l)
        for k in a:
            d[k] = int(a[k]) - int(b[k])
    except Exception:
        pass
    return d


def cpu(tag):
    try:
        m = re.search(r"client_cpu user=([\d.]+) sys=([\d.]+)", open(f"{R}/logs/{tag}.log").read())
        return float(m.group(1)) + float(m.group(2))
    except Exception:
        return None


def f(r, k):
    return float(r[k])


def pct(a, b):
    return f"{(b - a) / a * 100:+.1f}%" if a else "n/a"


data = {}
for s, _ in SCEN:
    for v in ("orig", "opt"):
        t = f"{s}__{v}"
        data[(s, v)] = (rows(t), status(t), cpu(t))

print("### Throughput and latency (total, 10 clients, 600 s each)\n")
print("| Scenario | Variant | ops/s | mean µs | p50 µs | p99 µs | p99.9 µs | max µs | errors |")
print("|---|---|---:|---:|---:|---:|---:|---:|---:|")
for s, name in SCEN:
    o, n = data[(s, "orig")][0], data[(s, "opt")][0]
    if not o or not n:
        print(f"| {name} | (missing) | | | | | | | |")
        continue
    o, n = o["total"], n["total"]
    for lab, r in (("original", o), ("optimised", n)):
        print(f"| {name} | {lab} | {f(r,'ops_per_s'):,.0f} | {f(r,'svc_mean_us'):,.0f} | {f(r,'svc_p50_us'):,.0f} | "
              f"{f(r,'svc_p99_us'):,.0f} | {f(r,'svc_p999_us'):,.0f} | {f(r,'svc_max_us'):,.0f} | {r['err']} |")
    print(f"| | **change** | **{pct(f(o,'ops_per_s'), f(n,'ops_per_s'))}** | {pct(f(o,'svc_mean_us'), f(n,'svc_mean_us'))} | "
          f"{pct(f(o,'svc_p50_us'), f(n,'svc_p50_us'))} | {pct(f(o,'svc_p99_us'), f(n,'svc_p99_us'))} | "
          f"{pct(f(o,'svc_p999_us'), f(n,'svc_p999_us'))} | {pct(f(o,'svc_max_us'), f(n,'svc_max_us'))} | |")

print("\n### Per-pattern latency in the mixed runs (µs)\n")
print("| Run | Pattern | Variant | ops | mean | p50 | p99 | p99.9 |")
print("|---|---|---|---:|---:|---:|---:|---:|")
for s in ("mix12_max", "mix12_paced"):
    o, n = data[(s, "orig")][0], data[(s, "opt")][0]
    if not o or not n:
        continue
    for pat in o:
        if pat == "total" or pat not in n:
            continue
        for lab, r in (("original", o[pat]), ("optimised", n[pat])):
            print(f"| {s} | {pat} | {lab} | {int(f(r,'ops')):,} | {f(r,'svc_mean_us'):,.0f} | {f(r,'svc_p50_us'):,.0f} | "
                  f"{f(r,'svc_p99_us'):,.0f} | {f(r,'svc_p999_us'):,.0f} |")

print("\n### Server work per 1000 operations (delta of MariaDB global counters)\n")
keys = ["Questions", "Com_set_option", "Com_begin", "Com_commit", "Com_stmt_execute", "Com_stmt_prepare", "Bytes_sent", "Bytes_received", "Connections"]
print("| Scenario | Variant | " + " | ".join(keys) + " |")
print("|---|---|" + "---:|" * len(keys))
for s, name in SCEN:
    for v, lab in (("orig", "original"), ("opt", "optimised")):
        r, st, _ = data[(s, v)]
        if not r or not st:
            continue
        ops = f(r["total"], "ops")
        cells = []
        for k in keys:
            x = st.get(k)
            cells.append("n/a" if x is None else (f"{x:,}" if k == "Connections" else f"{x / ops * 1000:,.1f}"))
        print(f"| {name} | {lab} | " + " | ".join(cells) + " |")

print("\n### Client CPU per operation (user+sys of the mbeperf processes)\n")
print("| Scenario | Original µs/op | Optimised µs/op | Change |")
print("|---|---:|---:|---:|")
for s, name in SCEN:
    (ro, _, co), (rn, _, cn) = data[(s, "orig")], data[(s, "opt")]
    if not ro or not rn or co is None or cn is None:
        continue
    a = co / f(ro["total"], "ops") * 1e6
    b = cn / f(rn["total"], "ops") * 1e6
    print(f"| {name} | {a:,.1f} | {b:,.1f} | {pct(a, b)} |")
