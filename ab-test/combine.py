"""Merges the CSVs of the containers of one run into <tag>.csv, same columns as mbeperf's.
Counters and rates are summed. mean and p50/p90 are averages weighted by operations; p99, p99.9
and max are the worst container's (percentiles can't be merged exactly from percentiles)."""
import csv, glob, sys
out, tag = sys.argv[1], sys.argv[2]
files = sorted(glob.glob(f"{out}/raw/{tag}_pod*.csv"))
tables = [list(csv.DictReader(open(f))) for f in files]
header = list(tables[0][0].keys())
SUM = {"clients", "ops", "ops_per_s", "ok", "miss", "race", "err", "late", "rows"}
WAVG = {"svc_mean_us", "svc_p50_us", "svc_p90_us", "sched_mean_us", "sched_p50_us"}
MAXC = {"svc_p99_us", "svc_p999_us", "svc_max_us", "sched_p99_us", "sched_max_us", "wall_s"}
rows = []
for pat in [r["pattern"] for r in tables[0]]:
    part = [next(r for r in t if r["pattern"] == pat) for t in tables]
    row = {"pattern": pat, "rate_target": part[0]["rate_target"]}
    ops = [float(p["ops"]) for p in part]
    for col in header:
        if col in SUM:
            row[col] = "%.2f" % sum(float(p[col]) for p in part) if col == "ops_per_s" else int(sum(float(p[col]) for p in part))
        elif col in WAVG:
            row[col] = "%.2f" % (sum(float(p[col]) * o for p, o in zip(part, ops)) / max(sum(ops), 1))
        elif col in MAXC:
            row[col] = max(float(p[col]) for p in part)
    rows.append(row)
with open(f"{out}/{tag}.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=header); w.writeheader(); w.writerows(rows)
