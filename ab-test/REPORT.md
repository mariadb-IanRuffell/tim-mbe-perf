# my.c: original vs optimised — A/B benchmark report

Run on llama.local, 18 Nov 2026. Both variants were built from the same source tree
(`wlib-mbe-sql-share`); only `src/my.c` differs.

| | |
|---|---|
| **Original** | `my.c.orig`, the backend as received |
| **Optimised** | `my.c`, the reviewed version in this repo (see the README for the change list) |

## Summary

1. **The original build cannot complete a sustained p4 scan; the optimised one can.** With 10
   clients running unthrottled, the original failed after about 5 min 50 s in both attempts, with
   `mysql_stmt_execute failed (errno 2008): Client run out of memory`, then `2014: Commands out of
   sync` on every call after that. The optimised build ran the full 10 minutes, twice, with 0
   errors. The cause is not identified (see [Open question](#open-question-the-p4-failure)).
2. **The optimised build sends about 17–20% fewer statements** for patterns that take a record
   lock (p2, p5, mixed): 3 round trips of lock handling become 2. The `SET autocommit` statements
   are gone entirely.
3. **It uses 8–17% less client CPU per operation** on every pattern except p1, which is unchanged.
4. **Throughput and latency barely move on the lock and write patterns.** p2 and p5 are within 2%
   of each other, which is inside the run-to-run noise. They look bound by the commit on the
   server (see [Interpretation](#interpretation)), so removing round trips does not show up there.
5. **p4 scan is about 7–10% faster** (and 12% cheaper on client CPU). **The unthrottled mixed run
   is 11% faster**, but that is one pair of runs and the isolated p2 and p5 runs do not show a
   comparable gain, so treat it as unconfirmed.

Nothing in the optimised build was slower in a way that is larger than the noise.

## Method

- **Workload:** `mbeperf`, 10 client processes, unthrottled (closed loop) except where noted,
  `--p5-lock direct`, 10,000 rows, a fresh table loaded before every run, 2 s warm-up,
  600 s measured per run.
- **Scenarios:** p1 peek, p2 upsert, p5 alt-key read with lock, p4 scan (100 rows), a mixed
  workload `p1=7,p2=45,p5=45,p4=3` unthrottled, and the same mix paced at 2,000 ops/s (equal
  load for both, so latency is comparable).
- **Order:** the two variants alternate within each scenario and the order flips from one
  scenario to the next, so slow drift on the host is shared between them.
- **Database:** a dedicated MariaDB 12.3.3 container (`mbe-ab-db`) with the same defaults as the
  existing `mbecmp-db123`: `innodb_flush_log_at_trx_commit=1`, 128 MB buffer pool,
  REPEATABLE-READ, binary log off. Client and server are separate containers on one Docker
  bridge network on a 32-core, 31 GB host that also runs Prometheus and Grafana.
- **Measured:** `mbeperf` throughput and latency; deltas of MariaDB global status counters
  across each run; user+sys CPU of the `mbeperf` processes; container memory every 20 s.
- **Amount of data:** 12 scored runs of 10 minutes (about an hour of measured load per variant),
  plus two extra p4 runs for diagnosis.

### Things that went wrong and how they were handled

- The first pass lost the p4 original run and both `mix12_max` runs. The original's error spam
  wrote a 16.5 GB log and filled the disk, so the next setups failed. After freeing the space
  and capping log size at 20 MB, `mix12_max` was rerun for both variants (optimised first this
  time, so that pair is not order-balanced).
- **The p4 original number is from a 240 s run, not 600 s**, because the original fails before 600 s
  (it passed at 240 s). It is compared against the optimised 600 s run. The optimised build has
  two p4 runs (29,939 and 30,823 ops/s, 3% apart), which is the only noise estimate available.

## Results

### Throughput and latency (total, 10 clients, 600 s each)

| Scenario | Variant | ops/s | mean µs | p50 µs | p99 µs | p99.9 µs | max µs | errors |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| p1 peek (read by key) | original | 290,651 | 31 | 20 | 66 | 106 | 4,243 | 0 |
| p1 peek (read by key) | optimised | 299,375 | 30 | 20 | 66 | 98 | 4,804 | 0 |
| | **change** | **+3.0%** | -2.9% | +0.0% | +0.0% | -7.7% | +13.2% | |
| p2 upsert | original | 3,729 | 2,485 | 2,359 | 5,767 | 16,777 | 61,642 | 0 |
| p2 upsert | optimised | 3,646 | 2,543 | 2,359 | 7,864 | 18,874 | 114,350 | 0 |
| | **change** | **-2.2%** | +2.3% | +0.0% | +36.4% | +12.5% | +85.5% | |
| p5 alt-key read, locked | original | 3,734 | 2,482 | 2,359 | 5,767 | 16,777 | 36,958 | 0 |
| p5 alt-key read, locked | optimised | 3,749 | 2,471 | 2,359 | 5,767 | 16,777 | 202,460 | 0 |
| | **change** | **+0.4%** | -0.4% | +0.0% | +0.0% | +0.0% | +447.8% | |
| p4 scan (100 rows) | original | 27,963 | 328 | 295 | 492 | 655 | 7,271 | 0 |
| p4 scan (100 rows) | optimised | 29,939 | 305 | 295 | 492 | 786 | 5,583 | 0 |
| | **change** | **+7.1%** | -6.9% | +0.0% | +0.0% | +20.0% | -23.2% | |
| mix12, unthrottled | original | 2,429 | 3,829 | 4,194 | 9,437 | 16,777 | 36,739 | 0 |
| mix12, unthrottled | optimised | 2,697 | 3,445 | 4,194 | 7,864 | 18,874 | 37,005 | 0 |
| | **change** | **+11.0%** | -10.0% | +0.0% | -16.7% | +12.5% | +0.7% | |
| mix12, 2000 ops/s | original | 1,895 | 3,048 | 3,408 | 9,437 | 16,777 | 41,909 | 0 |
| mix12, 2000 ops/s | optimised | 1,890 | 3,116 | 3,408 | 10,486 | 20,972 | 33,718 | 0 |
| | **change** | **-0.2%** | +2.2% | +0.0% | +11.1% | +25.0% | -19.5% | |

### Per-pattern latency in the mixed runs (µs)

| Run | Pattern | Variant | ops | mean | p50 | p99 | p99.9 |
|---|---|---|---:|---:|---:|---:|---:|
| mix12_max | p1 peek | original | 102,025 | 51 | 53 | 197 | 295 |
| mix12_max | p1 peek | optimised | 113,142 | 61 | 57 | 197 | 295 |
| mix12_max | p2 upsert | original | 655,307 | 4,237 | 4,194 | 9,437 | 16,777 |
| mix12_max | p2 upsert | optimised | 727,786 | 3,812 | 4,194 | 8,389 | 18,874 |
| mix12_max | p4 scan | original | 43,618 | 385 | 426 | 786 | 918 |
| mix12_max | p4 scan | optimised | 48,550 | 355 | 393 | 721 | 918 |
| mix12_max | p5 altkey | original | 656,613 | 4,237 | 4,194 | 9,437 | 16,777 |
| mix12_max | p5 altkey | optimised | 729,006 | 3,810 | 4,194 | 8,389 | 18,874 |
| mix12_paced | p1 peek | original | 79,655 | 62 | 57 | 180 | 229 |
| mix12_paced | p1 peek | optimised | 79,457 | 63 | 57 | 197 | 246 |
| mix12_paced | p2 upsert | original | 511,452 | 3,352 | 3,408 | 10,486 | 16,777 |
| mix12_paced | p2 upsert | optimised | 510,207 | 3,431 | 3,408 | 10,486 | 20,972 |
| mix12_paced | p4 scan | original | 33,925 | 399 | 459 | 786 | 918 |
| mix12_paced | p4 scan | optimised | 33,855 | 356 | 393 | 721 | 852 |
| mix12_paced | p5 altkey | original | 511,999 | 3,383 | 3,408 | 10,486 | 16,777 |
| mix12_paced | p5 altkey | optimised | 510,782 | 3,458 | 3,408 | 10,486 | 20,972 |

### Server work per 1000 operations (delta of MariaDB global counters)

| Scenario | Variant | Questions | Com_set_option | Com_begin | Com_commit | Com_stmt_execute | Com_stmt_prepare | Bytes_sent | Bytes_received | Connections |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| p1 peek (read by key) | original | 1,003.6 | 0.0 | 0.0 | 0.0 | 1,003.6 | 0.0 | 184,656.6 | 83,296.2 | 11 |
| p1 peek (read by key) | optimised | 1,003.6 | 0.0 | 0.0 | 0.0 | 1,003.6 | 0.0 | 184,665.6 | 83,300.2 | 11 |
| p2 upsert | original | 5,020.8 | 2,008.3 | 0.0 | 1,004.2 | 2,008.3 | 0.0 | 266,902.3 | 360,492.9 | 11 |
| p2 upsert | optimised | 4,016.8 | 0.0 | 1,004.2 | 1,004.2 | 2,008.4 | 0.0 | 218,704.9 | 340,421.9 | 11 |
| p5 alt-key read, locked | original | 6,023.6 | 2,007.9 | 0.0 | 1,003.9 | 3,011.8 | 0.0 | 491,929.1 | 402,577.2 | 11 |
| p5 alt-key read, locked | optimised | 5,020.8 | 0.0 | 1,004.2 | 1,004.2 | 3,012.5 | 0.0 | 443,845.3 | 382,588.9 | 11 |
| p4 scan (100 rows) | original | 3,028.0 | 0.0 | 0.0 | 0.0 | 3,028.0 | 0.0 | 27,166,213.2 | 381,531.9 | 11 |
| p4 scan (100 rows) | optimised | 3,011.2 | 0.0 | 0.0 | 0.0 | 3,011.2 | 0.0 | 27,015,178.7 | 379,406.0 | 11 |
| mix12, unthrottled | original | 5,130.0 | 1,807.0 | 0.0 | 903.5 | 2,419.5 | 0.0 | 1,164,376.6 | 360,547.2 | 11 |
| mix12, unthrottled | optimised | 4,238.7 | 0.0 | 906.1 | 906.1 | 2,426.5 | 0.0 | 1,126,177.0 | 343,464.5 | 11 |
| mix12, 2000 ops/s | original | 5,128.3 | 1,806.5 | 0.0 | 903.3 | 2,418.5 | 0.1 | 1,161,649.8 | 360,414.2 | 11 |
| mix12, 2000 ops/s | optimised | 4,225.1 | 0.0 | 903.3 | 903.3 | 2,418.5 | 0.1 | 1,118,579.9 | 342,355.4 | 11 |

### Client CPU per operation (user+sys of the mbeperf processes)

| Scenario | Original µs/op | Optimised µs/op | Change |
|---|---:|---:|---:|
| p1 peek (read by key) | 12.7 | 12.7 | +0.1% |
| p2 upsert | 75.0 | 68.4 | -8.8% |
| p5 alt-key read, locked | 84.1 | 76.5 | -9.0% |
| p4 scan (100 rows) | 206.2 | 180.7 | -12.4% |
| mix12, unthrottled | 82.0 | 75.3 | -8.1% |
| mix12, 2000 ops/s | 83.7 | 69.5 | -17.0% |

## Interpretation

**Why throughput is flat on p2 and p5.** Both variants run about 2.4 ms per operation at 10
clients, against 31 µs for p1, which also has no lock. The difference between p1 and p2/p5 is the
transaction: one `COMMIT` per operation (1,004 per 1,000 ops). With
`innodb_flush_log_at_trx_commit=1` the commit waits for the log to be flushed, so the time is
probably dominated by the server's durable commit. The optimised build removes about a fifth of the
statements, which saves client CPU and some network traffic but not the commit wait. This is an
inference from the counters and latencies, not something I measured directly: I did not capture
fsync counters or run with a relaxed flush setting.

If your real deployment commits more cheaply (e.g. `innodb_flush_log_at_trx_commit=2`, or a
faster log device), the round-trip saving would be a larger share of the total, and the
difference should show. That is worth a follow-up run; I have not tested it.

**Where the gains are real.** The statement counts are exact and repeatable (`Com_set_option`
2,008 → 0 per 1,000 ops on p2, and so on). Client CPU per operation is lower in every locked or
scanned pattern, and p4 throughput is up about 7–10%.

**Noise.** Most cells are a single run. The p4 pair says run-to-run spread is about 3%, so
differences under roughly 3% (p1, p2, p5, paced mix) should be read as "no difference". The single
largest-latency samples (`max` column) are one-off stalls (e.g. 202 ms on p5 optimised, 114 ms on
p2 optimised) and are not reflected in p99.9.

## Open question: the p4 failure

The original build fails a sustained p4 scan, and the optimised one does not. I do not know why.

What is established:

- Same failure in both attempts at 10 clients (first error at 11:05:33 and 12:06:00, each about 5 min 50 s after the run
  started), so the same elapsed time both times. The 240 s run completed cleanly.
- The first error is `mysql_stmt_execute failed (errno 2008): Client run out of memory`. Every
  call after it fails with `2014: Commands out of sync`, so the error path leaves the statement
  in a state that no later call recovers from, and the client loops on errors.
- **It is not a simple memory leak.** Container memory stayed at about 16–22 MB for the original
  throughout the run (and about 14 MB for the optimised build); it does not grow before the failure.
  I first suspected a leak and the data does not support it.
- An earlier matrix on this host with a different build also failed on p4 (`c1_mix04`,
  `c10_mix04`), so this is not specific to this A/B setup.

What I have not established: the cause. The timing suggests a count or threshold being hit
rather than gradual growth. The main relevant difference is that the original calls
`mysql_stmt_store_result` for every page and the optimised one streams rows, which could matter
to the client library's allocation, but I have not confirmed that. A useful next step is to run
the original under `ltrace` or a debugger and see which allocation fails, or to repeat with
1 client and see whether it fails at the same operation count rather than the same elapsed time.

The failing error path is worth fixing regardless: after a failed `execute`, the statement
should be reset or the connection treated as broken, rather than producing an unbounded stream of
`2014` errors (here 110 million lines, 16.5 GB, in about 100 seconds).

## Limits of this comparison

- One run per cell, 10 clients, one dataset size (10,000 rows), one database configuration.
- Correctness was not checked by this benchmark beyond zero errors and the expected rows per
  operation. The optimised `my.c` has otherwise only passed a standalone functional test under
  ASan/UBSan.
- The two builds differ only in `my.c`, but `my.c.orig` differs from the `my.c` shipped in the
  source share (which has the `START TRANSACTION` change and URL redaction). This report
  compares `my.c.orig` with the optimised file, not with the shared one.
- Unthrottled closed-loop runs measure capacity, not the latency a real client would see; the
  paced mix is the closest to that.
- A different database or flush setting could change which variant wins.

## Reproducing

```bash
# two images, one per my.c, built from the same tree
docker build --platform linux/amd64 -t wlib-mbe-sql:ab-orig ...   # with src/my.c = my.c.orig
docker build --platform linux/amd64 -t wlib-mbe-sql:ab-opt  ...   # with src/my.c = my.c
docker run -d --name mbe-ab-db --network mbenet -e MARIADB_ROOT_PASSWORD=root \
  -e MARIADB_DATABASE=wlib_test mariadb:12.3
./run_ab.sh            # main matrix (about 2 h 10 min)
./run_extra.sh         # reruns and p4 memory sampling
python3 -I analyze.py results > results/tables.md
```

`run_ab.sh` and `run_extra.sh` expect to run on the Docker host (they use `docker exec` and
`/proc/loadavg`). Raw per-run CSVs, server counter snapshots, memory samples and trimmed logs
are in `results/`.
