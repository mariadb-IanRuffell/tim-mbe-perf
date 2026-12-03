#!/usr/bin/env python3
"""Markdown tables for the 44-run matrix (results dir given as argv[1])."""
import csv, os, sys
R = sys.argv[1]
MIXES = [("01", "p1 peek", "p1=1"), ("02", "p2 upsert", "p2=1"), ("03", "p3 generic", "p3=1"), ("04", "p4 scan", "p4=1"),
         ("05", "p5 alt-key, locked", "p5=1"), ("07", "p7 insert", "p7=1"),
         ("08", "p1 49 / p2 49 / p4 2", "p1=49,p2=49,p4=2"), ("09", "p1 33 / p2 33 / p3 33", "p1=33,p2=33,p3=33"),
         ("10", "p1 49 / p5 49 / p4 2", "p1=49,p5=49,p4=2"), ("11", "p1 33 / p5 33 / p3 33", "p1=33,p5=33,p3=33"),
         ("12", "p1 7 / p2 45 / p5 45 / p4 3 (realistic)", "p1=7,p2=45,p5=45,p4=3")]
SCALES = [1, 10, 100, 1000]
NOTES = {"c1000_mix04": "with errors", "c1000_mix01": "retry", "c1000_mix05": "retry", "c1000_mix11": "retry", "c1000_mix12": "retry"}


def load(tag):
    p = f"{R}/{tag}.csv"
    if not os.path.exists(p):
        return None
    return {r["pattern"]: r for r in csv.DictReader(open(p))}


def ms(x):
    v = float(x) / 1000
    return f"{v:,.1f}" if v < 100 else f"{v:,.0f}"


print("### Throughput, latency and scaling per mix\n")
print("Latency is the service time of the whole mix in milliseconds. Scaling is throughput relative to the previous scale "
      "(10 times the clients would be 10.0x).\n")
for num, name, mix in MIXES:
    print(f"**mix{num}: {name}** (`{mix}`)\n")
    print("| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |")
    print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    prev = None
    for c in SCALES:
        tag = f"c{c}_mix{num}"
        d = load(tag)
        if not d:
            print(f"| {c:,} | (missing) | | | | | | | | |")
            continue
        t = d["total"]
        ops = float(t["ops_per_s"])
        sc = f"{ops / prev:.1f}x" if prev else ""
        prev = ops
        print(f"| {c:,} | {ops:,.0f} | {sc} | {ms(t['svc_mean_us'])} | {ms(t['svc_p50_us'])} | {ms(t['svc_p99_us'])} | "
              f"{ms(t['svc_p999_us'])} | {ms(t['svc_max_us'])} | {t['err']} | {NOTES.get(tag, '')} |")
    print()

print("### Mean latency per pattern inside the mixed runs (ms)\n")
print("| Mix | Clients | " + " | ".join(["p1", "p2", "p3", "p4", "p5"]) + " |")
print("|---|---:|---:|---:|---:|---:|---:|")
for num, name, mix in MIXES[6:]:
    for c in SCALES:
        d = load(f"c{c}_mix{num}")
        if not d:
            continue
        cells = []
        for p in ("p1 peek", "p2 upsert", "p3 generic", "p4 scan", "p5 altkey"):
            cells.append(ms(d[p]["svc_mean_us"]) if p in d else "")
        print(f"| mix{num} | {c:,} | " + " | ".join(cells) + " |")

print("\n### Summary grid: throughput (ops/s) and mean latency (ms)\n")
print("| Mix | 1 client | 10 clients | 100 clients | 1,000 clients |")
print("|---|---:|---:|---:|---:|")
for num, name, mix in MIXES:
    cells = []
    for c in SCALES:
        d = load(f"c{c}_mix{num}")
        t = d["total"]
        flag = "*" if f"c{c}_mix{num}" == "c1000_mix04" else ""
        cells.append(f"{float(t['ops_per_s']):,.0f} / {ms(t['svc_mean_us'])}{flag}")
    print(f"| mix{num} {name} | " + " | ".join(cells) + " |")
print("\n\\* completed with 10 errors out of 1.18 million operations (lost connections).")
