# my.c: original vs optimised against a managed MariaDB cloud instance

Run on 2 Dec 2026 from a workstation over the internet (about 10 ms round trip, TLS), against a
MariaDB 12.3 Enterprise instance on MariaDB Cloud. This complements [REPORT.md](REPORT.md), which
used a database on the same host as the clients, where a round trip costs about 0.05 ms.

## Summary

1. **Over a real network the optimised build is clearly faster on every pattern that takes a
   record lock.** p2 upsert +21%, p5 locked alt-key read +16%, and the mixed workload +21%
   in throughput, with mean latency 13–18% lower.
2. **The gain matches the number of statements removed.** The optimised build sends 20% fewer
   statements on p2 and 17% fewer on p5. At this distance each statement costs about one round
   trip, so latency tracks statement count almost exactly (table below). On the local-database
   test the same saving did not show up, because the round trip was too cheap to matter next to
   the commit.
3. **p1 and p4 are unchanged** (+1.8% and −1.3%, inside the noise): they send the same statements
   in both builds.
4. 0 errors in all 10 runs.

## Method

Same design as REPORT.md: 10 client processes, unthrottled, `--p5-lock direct`, variants
alternating within each scenario with the order flipped each time. Differences:

| | This run |
|---|---|
| Duration | 180 s per run (not 600 s), 2,000 rows (not 10,000) |
| Scenarios | p1, p2, p5, p4, mix12 (no paced mix) |
| Client | A laptop running both images under amd64 emulation |
| Server | MariaDB 12.3 Enterprise, `innodb_flush_log_at_trx_commit=1`, REPEATABLE-READ, `max_connections=58` |
| TLS | Required by the account. The 32-bit client library (3.2.6) does not use TLS by default and neither `my.c` can request it, so **both builds carry the same small benchmark-only patch** ([tls-bench.patch](tls-bench.patch), enabled with `WMBE_MYSQL_SSL=1`). The repo's `my.c` is unchanged. Certificate verification was off. |

The instance was shared (a managed service with its own monitoring traffic) and I could not
control other load on it. A scratch database was created for the run and dropped afterwards;
nothing else on the instance was touched.

## Results

### Throughput and latency (total, 10 clients, 180 s each)

| Scenario | Variant | ops/s | mean µs | p50 µs | p99 µs | p99.9 µs | max µs | errors |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| p1 peek (read by key) | original | 1,075 | 9,280 | 9,437 | 16,777 | 25,166 | 125,173 | 0 |
| p1 peek (read by key) | optimised | 1,094 | 9,120 | 9,437 | 16,777 | 27,263 | 48,434 | 0 |
| | **change** | **+1.8%** | -1.7% | +0.0% | +0.0% | +8.3% | -61.3% | |
| p2 upsert | original | 210 | 47,474 | 50,332 | 75,497 | 100,663 | 298,991 | 0 |
| p2 upsert | optimised | 256 | 39,098 | 41,943 | 62,915 | 83,886 | 113,785 | 0 |
| | **change** | **+21.4%** | -17.6% | -16.7% | -16.7% | -16.7% | -61.9% | |
| p5 alt-key read, locked | original | 178 | 56,010 | 58,720 | 83,886 | 109,052 | 328,758 | 0 |
| p5 alt-key read, locked | optimised | 206 | 48,503 | 50,332 | 75,497 | 125,829 | 236,007 | 0 |
| | **change** | **+15.5%** | -13.4% | -14.3% | -10.0% | +15.4% | -28.2% | |
| p4 scan (100 rows) | original | 410 | 24,378 | 25,166 | 37,749 | 50,332 | 66,225 | 0 |
| p4 scan (100 rows) | optimised | 405 | 24,705 | 25,166 | 37,749 | 58,720 | 146,053 | 0 |
| | **change** | **-1.3%** | +1.3% | +0.0% | +0.0% | +16.7% | +120.5% | |
| mix12, unthrottled | original | 208 | 48,070 | 50,332 | 75,497 | 92,275 | 177,289 | 0 |
| mix12, unthrottled | optimised | 251 | 39,803 | 41,943 | 67,109 | 83,886 | 166,145 | 0 |
| | **change** | **+20.8%** | -17.2% | -16.7% | -11.1% | -9.1% | -6.3% | |

### Per-pattern latency in the mixed runs (µs)

| Run | Pattern | Variant | ops | mean | p50 | p99 | p99.9 |
|---|---|---|---:|---:|---:|---:|---:|
| mix12 | p1 peek | original | 2,606 | 8,665 | 8,389 | 16,777 | 20,972 |
| mix12 | p1 peek | optimised | 3,163 | 8,121 | 7,864 | 15,729 | 25,166 |
| mix12 | p2 upsert | original | 16,802 | 47,550 | 50,332 | 75,497 | 83,886 |
| mix12 | p2 upsert | optimised | 20,256 | 38,625 | 41,943 | 58,720 | 75,497 |
| mix12 | p4 scan | original | 1,115 | 29,811 | 29,360 | 46,137 | 61,246 |
| mix12 | p4 scan | optimised | 1,349 | 29,021 | 29,360 | 46,137 | 62,915 |
| mix12 | p5 altkey | original | 16,894 | 55,870 | 58,720 | 83,886 | 100,663 |
| mix12 | p5 altkey | optimised | 20,425 | 46,589 | 46,137 | 67,109 | 83,886 |

### Server work per 1000 operations (delta of MariaDB global counters)

| Scenario | Variant | Questions | Com_set_option | Com_begin | Com_commit | Com_stmt_execute | Com_stmt_prepare | Bytes_sent | Bytes_received | Connections |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| p1 peek (read by key) | original | 1,014.2 | 0.2 | 0.0 | 0.0 | 1,012.1 | n/a | 189,563.5 | 84,252.1 | 123 |
| p1 peek (read by key) | optimised | 1,014.3 | 0.2 | 0.0 | 0.0 | 1,012.4 | n/a | 189,241.6 | 84,255.7 | 121 |
| p2 upsert | original | 5,067.5 | 2,023.8 | 0.0 | 1,011.4 | 2,022.8 | n/a | 318,034.2 | 364,222.9 | 123 |
| p2 upsert | optimised | 4,056.0 | 0.9 | 1,011.9 | 1,011.9 | 2,023.8 | n/a | 265,267.2 | 343,898.4 | 121 |
| p5 alt-key read, locked | original | 6,089.0 | 2,026.9 | 0.0 | 1,012.8 | 3,038.5 | n/a | 548,237.3 | 407,592.5 | 121 |
| p5 alt-key read, locked | optimised | 5,074.6 | 1.1 | 1,012.8 | 1,012.8 | 3,038.3 | n/a | 498,747.0 | 387,164.0 | 122 |
| p4 scan (100 rows) | original | 3,041.6 | 0.5 | 0.0 | 0.0 | 3,036.4 | n/a | 27,087,852.9 | 383,211.9 | 122 |
| p4 scan (100 rows) | optimised | 3,042.3 | 0.5 | 0.0 | 0.0 | 3,036.9 | n/a | 27,092,712.5 | 383,292.5 | 122 |
| mix12, unthrottled | original | 5,186.7 | 1,824.5 | 0.0 | 911.7 | 2,441.3 | n/a | 1,219,506.2 | 365,131.9 | 121 |
| mix12, unthrottled | optimised | 4,268.5 | 0.9 | 910.4 | 910.4 | 2,439.3 | n/a | 1,173,675.9 | 346,236.3 | 121 |

### Client CPU per operation (user+sys of the mbeperf processes)

| Scenario | Original µs/op | Optimised µs/op | Change |
|---|---:|---:|---:|
| p1 peek (read by key) | 841.7 | 776.8 | -7.7% |
| p2 upsert | 3,106.4 | 2,473.2 | -20.4% |
| p5 alt-key read, locked | 3,791.1 | 3,303.5 | -12.9% |
| p4 scan (100 rows) | 2,910.5 | 3,020.9 | +3.8% |
| mix12, unthrottled | 3,195.0 | 2,668.2 | -16.5% |

The **Client CPU** table above is not meaningful: the clients ran under emulation on a laptop and
include TLS work. It is kept for completeness but I draw no conclusion from it.

## Latency follows statement count

Mean latency divided by statements per operation (from the server counters) gives the cost of one
statement. It is nearly constant, about 9–10 ms, so the saving is the number of round trips:

| Scenario | Variant | Statements/op | Mean latency | ms per statement |
|---|---|---:|---:|---:|
| p1 peek | original | 1.01 | 9.28 ms | 9.15 |
| p2 upsert | original | 5.07 | 47.5 ms | 9.37 |
| p2 upsert | optimised | 4.06 | 39.1 ms | 9.64 |
| p5 alt-key, locked | original | 6.09 | 56.0 ms | 9.20 |
| p5 alt-key, locked | optimised | 5.07 | 48.5 ms | 9.56 |

Removing one statement of five predicts 20% for p2 (measured 21%) and one of six predicts 17%
for p5 (measured 16%).

## What changed per lock

Original: `SET autocommit=0`, the reads and writes, `COMMIT`, `SET autocommit=1`.
Optimised: `START TRANSACTION`, the reads and writes, `COMMIT`.
The server counters show it exactly: `Com_set_option` goes from about 2,024 per 1,000 ops to
about 1, and `Com_begin` from 0 to about 1,012.

## Caveats

- One run per cell, 3 minutes each. The p1 and p4 pairs, which should show no difference, differ
  by +1.8% and −1.3%; that is the best estimate of the noise here. The p2, p5 and mix gains are
  several times larger than that and agree with the statement-count prediction.
- Over a network the per-statement cost is largely the round trip, so the gain scales with the
  distance to the database. A closer or farther instance would move the percentages.
- The p4 failure of the original build (see REPORT.md) was **not** tested here: it appeared after
  about 5 min 50 s, and these runs were 3 minutes.
- The first attempt at this run stalled: the original build's table-loading step was still
  running after 50 minutes. I stopped it and did not find the cause. It could have been the
  laptop's network connection. The original build sets no network read timeout, so a dropped
  connection can leave it waiting indefinitely. The optimised build sets a 60 s read timeout.
  This is unconfirmed and was not reproduced; the rerun with a watchdog completed normally.
- Certificate verification was disabled, so this run does not measure the cost of verification.

## Reproducing

```bash
export CLOUD_HOST=... CLOUD_USER=... CLOUD_PW=...    # never written to disk
# images built with tls-bench.patch applied to each my.c, tagged wlib-mbe-sql:cloud-orig / cloud-opt
mariadb -h $CLOUD_HOST -u $CLOUD_USER -p -e "create database wlib_test"
OUT=./cloud-results ./run_cloud.sh                   # about 40 min
python3 -I analyze_cloud.py cloud-results
mariadb -h $CLOUD_HOST -u $CLOUD_USER -p -e "drop database wlib_test"
```

The host name and user in the committed logs are replaced with `<cloud-host>` and `<cloud-user>`.
