#!/usr/bin/env python3
"""Charts (plain SVG, no dependencies) for the 16x64 large-load-generator report.

  python3 make_charts_16x64.py gcp-16x64-big img-16x64-big

Reads the per-mix CSVs, the server counter snapshots (status/), the load-VM CPU logs (logs/) and the dashboard
time series (dashboard-data/data.json) of the results directory, and writes the SVG files to the output directory."""
import calendar, csv, json, os, re, sys
from xml.sax.saxutils import escape

SRC, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
MIXES = [("01", "mix01 p1"), ("02", "mix02 p2"), ("03", "mix03 p3"), ("04", "mix04 p4 scan"), ("05", "mix05 p5"),
         ("07", "mix07 p7 insert"), ("08", "mix08 p1/p2/p4"), ("09", "mix09 p1/p2/p3"), ("10", "mix10 p1/p5/p4"),
         ("11", "mix11 p1/p5/p3"), ("12", "mix12 realistic")]
BLUE, ORANGE, GREEN, RED, PURPLE, GRAY, INK, MUTED, GRID = "#4c78a8", "#f58518", "#54a24b", "#e45756", "#b279a2", "#c8cfdb", "#1c2330", "#657084", "#e4e8ee"
FONT = "font-family=\"-apple-system,Segoe UI,Helvetica,Arial,sans-serif\""


def fmt(v):
    return f"{v/1e3:.1f}k" if v >= 1e4 else f"{v:,.0f}" if v >= 100 else f"{v:.1f}"


def nice(m):
    import math
    if m <= 0:
        return 1
    p = 10 ** math.floor(math.log10(m))
    f = m / p
    return (1 if f <= 1 else 2 if f <= 2 else 2.5 if f <= 2.5 else 5 if f <= 5 else 10) * p


def svg(w, h, body, title):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" role="img" aria-label="{escape(title)}">'
            f'<rect width="{w}" height="{h}" fill="#ffffff"/><g {FONT}>{body}</g></svg>')


def hbars(title, rows, series, unit, fname, xmax=None, note=None):
    """rows: [(label, [values per series])]; series: [(name, colour)]"""
    L, R, T = 150, 70, 52
    bh, gap = (16 if len(series) == 1 else 12), 8
    rh = len(series) * bh + gap
    H = T + len(rows) * rh + 34
    W = 760
    m = xmax or nice(max(v for _, vs in rows for v in vs) * 1.05)
    x = lambda v: L + v / m * (W - L - R)
    b = [f'<text x="{L}" y="22" font-size="15" font-weight="600" fill="{INK}">{escape(title)}</text>']
    if note:
        b.append(f'<text x="{L}" y="40" font-size="11" fill="{MUTED}">{escape(note)}</text>')
    for i in range(5):
        v = m * i / 4
        b.append(f'<line x1="{x(v):.1f}" y1="{T-6}" x2="{x(v):.1f}" y2="{H-30}" stroke="{GRID}"/>'
                 f'<text x="{x(v):.1f}" y="{H-14}" font-size="11" fill="{MUTED}" text-anchor="middle">{fmt(v)}</text>')
    b.append(f'<text x="{W-R}" y="{H-1}" font-size="11" fill="{MUTED}" text-anchor="end">{escape(unit)}</text>')
    for r, (label, vs) in enumerate(rows):
        y0 = T + r * rh
        b.append(f'<text x="{L-8}" y="{y0 + len(series)*bh/2 + 4:.1f}" font-size="12" fill="{INK}" text-anchor="end">{escape(label)}</text>')
        for s, v in enumerate(vs):
            y = y0 + s * bh
            b.append(f'<rect x="{L}" y="{y}" width="{max(1, x(v)-L):.1f}" height="{bh-2}" rx="2" fill="{series[s][1]}"/>'
                     f'<text x="{x(v)+5:.1f}" y="{y + bh - 4}" font-size="11" fill="{INK}">{fmt(v)}</text>')
    if len(series) > 1:
        lx = L
        for name, col in series:
            b.append(f'<rect x="{lx}" y="{H-8}" width="10" height="3" fill="{col}"/><text x="{lx+14}" y="{H-3}" font-size="11" fill="{MUTED}">{escape(name)}</text>')
            lx += 14 + 7 * len(name) + 18
    open(os.path.join(OUT, fname), "w").write(svg(W, H, "".join(b), title))


# ---- data -------------------------------------------------------------------------------------------------
def total(n):
    return [r for r in csv.DictReader(open(f"{SRC}/c1000_mix{n}.csv")) if r["pattern"] == "total"][0]


def status(n):
    rd = lambda f: dict(l.split("\t") for l in open(f).read().split("\n") if "\t" in l)
    b, a = rd(f"{SRC}/status/c1000_mix{n}.before"), rd(f"{SRC}/status/c1000_mix{n}.after")
    w0, w1 = map(int, open(f"{SRC}/status/c1000_mix{n}.window").read().split())
    return {k: (int(a[k]) - int(b[k])) / (w1 - w0) for k in a if k in b and a[k].isdigit() and b[k].isdigit()}, w0, w1


def load_cpu(n, w0, w1):
    avgs, peak = [], 0
    for v in range(5):
        xs, date = [], None
        for l in open(f"{SRC}/logs/c1000_mix{n}_cpu_vm{v}.txt"):
            m = re.search(r"(\d\d)/(\d\d)/(\d\d)\s", l)
            if m and "Linux" in l:
                date = (2000 + int(m.group(3)), int(m.group(1)), int(m.group(2)))
                continue
            m = re.match(r"(\d\d):(\d\d):(\d\d)\s+all\s", l)
            if m and date:
                t = calendar.timegm((*date, int(m.group(1)), int(m.group(2)), int(m.group(3)), 0, 0, 0))
                if w0 <= t <= w1:
                    xs.append(100 - float(l.split()[-1]))
        avgs.append(sum(xs) / len(xs))
        peak = max(peak, max(xs))
    return max(avgs), peak


tot = {n: total(n) for n, _ in MIXES}
st = {n: status(n) for n, _ in MIXES}

hbars("Throughput per mix, 1,000 clients", [(lab, [float(tot[n]["ops_per_s"])]) for n, lab in MIXES], [("ops/s", BLUE)],
      "operations per second", "01-throughput.svg", note="Sum over the 10 pods, 600 s measured after a 60 s ramp-up")
hbars("Latency of one operation of the mix", [(lab, [float(tot[n]["svc_mean_us"]) / 1000, float(tot[n]["svc_p99_us"]) / 1000]) for n, lab in MIXES],
      [("mean ms", BLUE), ("p99 ms (worst pod)", ORANGE)], "milliseconds", "02-latency.svg")
hbars("Statements per second on the server (30 s average)", [(lab, [st[n][0]["Questions"]]) for n, lab in MIXES], [("statements/s", GREEN)],
      "statements per second (server counter 'Questions')", "03-statements.svg",
      note="Read over the window in which all 10 pods were measuring")
hbars("Load-generator CPU", [(lab, list(load_cpu(n, st[n][1], st[n][2]))) for n, lab in MIXES],
      [("busiest VM, average", BLUE), ("highest 5 s sample on any VM", ORANGE)], "% of the VM's 16 vCPU", "04-load-cpu.svg", xmax=100,
      note="Five n2-standard-16 VMs, measuring window only")

# mean latency per pattern inside the mixed runs
pats = ["p1 peek", "p2 upsert", "p3 generic", "p4 scan", "p5 altkey"]
cols = [BLUE, ORANGE, GREEN, RED, PURPLE]
rows = []
for n, lab in MIXES:
    if n in ("08", "09", "10", "11", "12"):
        by = {r["pattern"]: float(r["svc_mean_us"]) / 1000 for r in csv.DictReader(open(f"{SRC}/c1000_mix{n}.csv"))}
        present = [(p, by[p], c) for p, c in zip(pats, cols) if p in by]
        rows.append((lab, present))
H = 52 + sum(len(p) * 12 + 8 for _, p in rows) + 40
W, L, R, T = 760, 150, 70, 52
mx = nice(max(v for _, p in rows for _, v, _ in p) * 1.05)
x = lambda v: L + v / mx * (W - L - R)
b = [f'<text x="{L}" y="22" font-size="15" font-weight="600" fill="{INK}">Mean latency per pattern inside the mixed runs</text>',
     f'<text x="{L}" y="40" font-size="11" fill="{MUTED}">Time of one pattern, in milliseconds</text>']
for i in range(5):
    v = mx * i / 4
    b.append(f'<line x1="{x(v):.1f}" y1="{T-6}" x2="{x(v):.1f}" y2="{H-34}" stroke="{GRID}"/><text x="{x(v):.1f}" y="{H-20}" font-size="11" fill="{MUTED}" text-anchor="middle">{fmt(v)}</text>')
y = T
for lab, present in rows:
    b.append(f'<text x="{L-8}" y="{y + len(present)*6 + 4}" font-size="12" fill="{INK}" text-anchor="end">{escape(lab)}</text>')
    for p, v, c in present:
        b.append(f'<rect x="{L}" y="{y}" width="{max(1, x(v)-L):.1f}" height="10" rx="2" fill="{c}"/><text x="{x(v)+5:.1f}" y="{y+9}" font-size="11" fill="{INK}">{fmt(v)}</text>')
        y += 12
    y += 8
lx = L
for p, c in zip(pats, cols):
    b.append(f'<rect x="{lx}" y="{H-10}" width="10" height="3" fill="{c}"/><text x="{lx+14}" y="{H-5}" font-size="11" fill="{MUTED}">{p}</text>')
    lx += 14 + 7 * len(p) + 18
open(os.path.join(OUT, "05-pattern-latency.svg"), "w").write(svg(W, H, "".join(b), "Mean latency per pattern"))

# timeline of the server counters across the last three mixes (from the dashboard's samples)
dash = json.load(open(f"{SRC}/dashboard-data/data.json"))["series"]
events = []
for line in open(f"{SRC}/run.log"):
    m = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (start|done) +c1000_mix(\d+)", line)
    if m:
        import time
        events.append((int(time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))), m.group(2), m.group(3)))
first = dash["db.stmts"][0][0]
last = dash["db.stmts"][-1][0]
W, H = 760, 400
L, R = 62, 14
panels = [("db.stmts", "Statements per second on the server (30 s average)", GREEN, None), ("db.lockwaits", "Row-lock waits per second (30 s average)", RED, None), ("db.running", "Threads running a statement", BLUE, None)]
ph = 88
b = [f'<text x="{L}" y="20" font-size="15" font-weight="600" fill="{INK}">Server counters during mix11, mix12 and mix04</text>']
tx = lambda t: L + (t - first) / (last - first) * (W - L - R)
for pi, (k, lab, col, _) in enumerate(panels):
    y0 = 40 + pi * (ph + 30)
    pts = [p for p in dash[k]]
    if k != "db.running":      # rates: the samples are 5 s apart with 1 s timestamps, so smooth over 30 s
        pts = [(pts[i][0], sum(v for _, v in pts[max(0, i - 5):i + 1]) / len(pts[max(0, i - 5):i + 1])) for i in range(len(pts))]
    m = nice(max(v for _, v in pts) * 1.08)
    ty = lambda v: y0 + ph - v / m * ph
    for e in [0, 1]:
        pass
    # ramp-up / reload shading: from each run's start to the start of its measuring window, and from the window's end to the run's end
    for t, kind, n in events:
        if kind == "start" and first <= t <= last:
            try:
                w0, w1 = map(int, open(f"{SRC}/status/c1000_mix{n}.window").read().split())
            except OSError:
                continue
            b.append(f'<rect x="{tx(t):.1f}" y="{y0}" width="{max(0, tx(w0)-tx(t)):.1f}" height="{ph}" fill="{GRAY}" opacity="0.45"/>')
            end = [e[0] for e in events if e[1] == "done" and e[2] == n][0]
            b.append(f'<rect x="{tx(w1):.1f}" y="{y0}" width="{max(0, tx(end)-tx(w1)):.1f}" height="{ph}" fill="{GRAY}" opacity="0.45"/>')
            if pi == 0:
                b.append(f'<text x="{tx(t)+3:.1f}" y="{y0-5}" font-size="11" fill="{MUTED}">mix{n}</text>')
    for i in range(3):
        v = m * i / 2
        b.append(f'<line x1="{L}" y1="{ty(v):.1f}" x2="{W-R}" y2="{ty(v):.1f}" stroke="{GRID}"/><text x="{L-6}" y="{ty(v)+4:.1f}" font-size="11" fill="{MUTED}" text-anchor="end">{fmt(v)}</text>')
    d = "M" + " L".join(f"{tx(t):.1f},{ty(v):.1f}" for t, v in pts)
    b.append(f'<path d="{d}" fill="none" stroke="{col}" stroke-width="1.4"/>')
    b.append(f'<text x="{W-R}" y="{y0+12}" font-size="11" fill="{MUTED}" text-anchor="end">{escape(lab)}</text>')
for i in range(6):
    t = first + (last - first) * i / 5
    hh = time.strftime("%H:%M", time.localtime(t))
    b.append(f'<text x="{tx(t):.1f}" y="{H-6}" font-size="11" fill="{MUTED}" text-anchor="middle">{hh}</text>')
b.append(f'<rect x="{L}" y="{H-24}" width="10" height="8" fill="{GRAY}" opacity="0.45"/><text x="{L+14}" y="{H-16}" font-size="11" fill="{MUTED}">ramp-up, pod start and table reload (not measured)</text>')
open(os.path.join(OUT, "06-timeline.svg"), "w").write(svg(W, H, "".join(b), "Server counters over time"))
print("written", sorted(os.listdir(OUT)))
