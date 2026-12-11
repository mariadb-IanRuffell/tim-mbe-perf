#!/usr/bin/env python3
"""Live collector for the benchmark dashboard.

Streams CPU, memory and network counters from the load-generator VMs (read from /proc over ssh) and a set
of global status counters from the MariaDB server (through a client container on the first VM), turns them
into rates and writes them to data.json next to this file, every 5 seconds. index.html reads that file.

  [SSH_USER=...] [SSH_KEY=...] VMS="ip1 ip2 ..." CLOUD_HOST=... CLOUD_USER=... CLOUD_PW=... python3 collect.py <results dir>

The password goes to the VM over ssh's stdin and is not written to disk. The results dir is the one the
benchmark driver writes to (run.log, c1000_mix*.csv, logs/*_cpu_vm*.txt): it supplies the mix markers, the
per-mix results and the CPU history of the runs that are already finished.
"""
import calendar, csv, glob, json, os, re, subprocess, sys, threading, time
from collections import deque

HERE = os.path.dirname(os.path.abspath(__file__))
RESULTS = os.path.abspath(sys.argv[1])
VMS = os.environ["VMS"].split()
HOST, USER, PW = os.environ["CLOUD_HOST"], os.environ["CLOUD_USER"], os.environ["CLOUD_PW"]
KEEP = 4 * 3600            # seconds of history in data.json
PERIOD = 5                 # seconds between samples
SSH_USER = os.environ.get("SSH_USER", "ian_ruffell")
SSH = ["ssh", "-i", os.path.expanduser(os.environ.get("SSH_KEY", "~/.ssh/google_compute_engine")), "-o", "StrictHostKeyChecking=no",
       "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=15",
       "-o", "ServerAliveInterval=20"]
STATUS = ["Questions", "Com_commit", "Bytes_sent", "Bytes_received", "Threads_running", "Threads_connected",
          "Innodb_row_lock_waits", "Innodb_row_lock_current_waits", "Innodb_data_fsyncs",
          "Innodb_buffer_pool_reads", "Innodb_buffer_pool_read_requests", "Aborted_connects"]

lock = threading.Lock()
series = {}                # name -> deque of [t, value]
latest = {}


def put(name, t, v):
    with lock:
        s = series.setdefault(name, deque())
        s.append([t, round(v, 3)])
        while s and s[0][0] < t - KEEP:
            s.popleft()


def stream(cmd, script, handler, label):
    """Runs cmd with script on its stdin and gives every output line to handler; reconnects if it ends"""
    while True:
        try:
            p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            p.stdin.write(script)
            p.stdin.close()
            for line in p.stdout:
                handler(line.rstrip("\n"))
            p.wait()
        except Exception as e:  # keep going: the dashboard should outlive a dropped ssh connection
            print(label, "error", e, file=sys.stderr)
        time.sleep(5)


# ---- load generators -------------------------------------------------------------------------------------
VM_SCRIPT = f"""while :; do echo T $(date +%s); head -1 /proc/stat; grep -E '^(MemTotal|MemAvailable)' /proc/meminfo
grep -E '^ *(ens|eth)' /proc/net/dev; echo E; sleep {PERIOD}; done
"""


def vm_handler(i):
    cur, prev = {}, {}

    def handle(line):
        nonlocal cur, prev
        if line.startswith("T "):
            cur = {"t": int(line[2:]), "rx": 0, "tx": 0}
        elif line.startswith("cpu "):
            f = [int(x) for x in line.split()[1:]]
            cur["idle"], cur["total"] = f[3] + f[4], sum(f[:8])
        elif line.startswith("MemTotal"):
            cur["mt"] = int(line.split()[1])
        elif line.startswith("MemAvailable"):
            cur["ma"] = int(line.split()[1])
        elif ":" in line and line.strip().split(":")[0].startswith(("ens", "eth")):
            f = line.split(":", 1)[1].split()
            cur["rx"] += int(f[0])
            cur["tx"] += int(f[8])
        elif line == "E" and "total" in cur:
            if prev and cur["t"] > prev["t"]:
                dt = cur["t"] - prev["t"]
                put(f"vm{i}.cpu", cur["t"], 100 * (1 - (cur["idle"] - prev["idle"]) / max(1, cur["total"] - prev["total"])))
                put(f"vm{i}.rx", cur["t"], (cur["rx"] - prev["rx"]) / dt / 1e6)
                put(f"vm{i}.tx", cur["t"], (cur["tx"] - prev["tx"]) / dt / 1e6)
            put(f"vm{i}.mem", cur["t"], 100 * (1 - cur["ma"] / cur["mt"]))
            prev = cur
    return handle


# ---- database server -----------------------------------------------------------------------------------------
_NAMES = ",".join("'%s'" % n for n in STATUS)
DB_SCRIPT = f"""export PW={json.dumps(PW)}
cat >/tmp/dbmon.sh <<'EOF'
while :; do
  echo T $(date +%s)
  mariadb -h {HOST} -u {USER} -N -e "show global status where Variable_name in ({_NAMES})" 2>/dev/null
  echo E
  sleep {PERIOD}
done
EOF
sudo docker run --rm -e MYSQL_PWD="$PW" -v /tmp/dbmon.sh:/dbmon.sh:ro mariadb:11.4 sh /dbmon.sh
"""


def db_handler():
    cur, prev = {}, {}

    def handle(line):
        nonlocal cur, prev
        if line.startswith("T "):
            cur = {"t": int(line[2:])}
        elif line == "E":
            if prev and cur["t"] > prev["t"] and all(s in cur for s in STATUS):
                dt = cur["t"] - prev["t"]
                d = lambda k: (cur[k] - prev[k]) / dt
                t = cur["t"]
                put("db.stmts", t, d("Questions"))
                put("db.commits", t, d("Com_commit"))
                put("db.tx", t, d("Bytes_sent") / 1e6)
                put("db.rx", t, d("Bytes_received") / 1e6)
                put("db.lockwaits", t, d("Innodb_row_lock_waits"))
                put("db.fsyncs", t, d("Innodb_data_fsyncs"))
                put("db.bpreads", t, d("Innodb_buffer_pool_reads"))
                reqs = d("Innodb_buffer_pool_read_requests")
                put("db.bphit", t, 100 * (1 - d("Innodb_buffer_pool_reads") / reqs) if reqs > 0 else 100)
                put("db.aborted", t, cur["Aborted_connects"] - prev["Aborted_connects"])
            if all(s in cur for s in STATUS):
                put("db.running", cur["t"], cur["Threads_running"])
                put("db.connected", cur["t"], cur["Threads_connected"])
                put("db.lockcur", cur["t"], cur["Innodb_row_lock_current_waits"])
                prev = cur
        elif "\t" in line:
            k, v = line.split("\t", 1)
            try:
                cur[k] = int(v)
            except ValueError:
                pass
    return handle


# ---- results of the benchmark runs -------------------------------------------------------------------------
def parse_log():
    events = []
    p = os.path.join(RESULTS, "run.log")
    if not os.path.exists(p):
        return events
    for line in open(p, errors="replace"):
        m = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) (start|done) +c1000_mix(\d+)", line)
        if m:
            t = int(time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")))
            events.append({"t": t, "kind": m.group(2), "mix": m.group(3)})
    return events


def parse_results():
    out = []
    for f in sorted(glob.glob(os.path.join(RESULTS, "c1000_mix*.csv"))):
        for r in csv.DictReader(open(f)):
            if r["pattern"] == "total":
                out.append({"mix": re.search(r"mix(\d+)", f).group(1), "ops": float(r["ops_per_s"]),
                            "mean_ms": float(r["svc_mean_us"]) / 1000, "p99_ms": float(r["svc_p99_us"]) / 1000,
                            "errors": int(r["err"])})
    return out


def backfill_cpu():
    """CPU history of the runs that finished before the collector started (sar logs, 5 s samples, VM clock = UTC)"""
    for f in glob.glob(os.path.join(RESULTS, "logs", "c1000_mix*_cpu_vm*.txt")):
        i = int(re.search(r"_vm(\d+)\.txt", f).group(1))
        date = None
        for line in open(f, errors="replace"):
            m = re.search(r"(\d\d)/(\d\d)/(\d\d)\s", line)
            if m and date is None and "Linux" in line:
                date = (2000 + int(m.group(3)), int(m.group(1)), int(m.group(2)))
                continue
            m = re.match(r"(\d\d):(\d\d):(\d\d)\s+all\s", line)
            if m and date:
                t = calendar.timegm((*date, int(m.group(1)), int(m.group(2)), int(m.group(3)), 0, 0, 0))
                put(f"vm{i}.cpu.hist", t, 100 - float(line.split()[-1]))


def write_loop():
    path = os.path.join(HERE, "data.json")
    while True:
        with lock:
            snap = {k: list(v) for k, v in series.items()}
        doc = {"now": int(time.time()), "vms": [f"load{i + 1}" for i in range(len(VMS))], "series": snap,
               "events": parse_log(), "results": parse_results()}
        with open(path + ".tmp", "w") as fh:
            json.dump(doc, fh, separators=(",", ":"))
        os.replace(path + ".tmp", path)
        time.sleep(PERIOD)


if __name__ == "__main__":
    backfill_cpu()
    for i, ip in enumerate(VMS):
        threading.Thread(target=stream, args=(SSH + [f"{SSH_USER}@{ip}", "bash -s"], VM_SCRIPT, vm_handler(i), f"vm{i}"), daemon=True).start()
    threading.Thread(target=stream, args=(SSH + [f"{SSH_USER}@{VMS[0]}", "bash -s"], DB_SCRIPT, db_handler(), "db"), daemon=True).start()
    write_loop()
