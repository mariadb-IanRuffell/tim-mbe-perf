# Enscribe performance test matrix: MariaDB cloud, optimised `my.c`

The test matrix from `Enscribe Performance Test.md`, run against the MariaDB cloud instance with the optimised `my.c`: 11 mixes at 4 client scales, 10 minutes each, 44 runs in total. The numbers below are one run per cell and have not been repeated.

| | |
|---|---|
| Server | MariaDB 12.3.3 Enterprise (managed), REPEATABLE-READ, `innodb_flush_log_at_trx_commit=1`, `max_connections` raised from 58 to 2000 for this test |
| Load generator | `llama.local`, about 2.4 ms round trip to the instance, over TLS |
| Build | optimised `my.c` (md5 `47e4aaea…`) plus the benchmark-only TLS patch (`tls-bench.patch`); certificate verification is off |
| Command per run | `mbeperf --no-setup -r 10000 -d 600 -j <clients> -m <mix> --p5-lock direct --csv …` |
| Scales | 1, 10, 100 clients in one container; 1,000 clients as 10 pods of 100 (`--key-offset` per pod) |
| Between runs | the table is dropped, recreated and loaded with 10,000 rows. At the end the scratch database was dropped. |
| Dates | 2026-12-02 16:21 to 2026-12-03 01:58 |

p6 does not exist in the EIR analysis, so the matrix has 11 mixes. That gives 44 runs, not 48.

**Update, 3 December:** the 1,000-client runs were repeated with the load generated from five GCP VMs in europe-west2 (see "Re-run of the 1,000-client runs from GCP"). That removed the client-side errors and retries, raised throughput by about 45% on every mix and, most importantly, **showed that the p4 ceiling described in the first version of this report was the link from `llama.local`, not the database.** The sections below that compare scales still describe the `llama.local` runs, and are corrected where the GCP runs disagree.

## Result in short

- **Scaling is close to linear up to 100 clients, and weaker at 1,000.** Up to 100 clients, 10 times the clients gives 7.6 to 10.4 times the throughput on every mix except p4, and mean latency barely moves. At 1,000 clients the same step gives only 1.3 to 5.6 times the throughput and latency rises.
- **p1 and p3 (reads) are fast.** About 2.3 ms mean, which is the network round trip, so the database adds almost nothing. They reach 39,000 ops/s at 100 clients and 52,000 to 61,000 ops/s at 1,000.
- **p2 and p5 (the locked cycles) dominate the realistic mix.** They cost 15 to 26 ms each at low load because every operation is several statements and a commit that waits on a log flush. Mix 12 (the realistic one) reaches 4,778 ops/s at 100 clients and 11,904 ops/s at 1,000, with 76 ms mean latency at 1,000.
- **p4 (scan) was limited by the link from the load generator, not by the database.** Each scan returns about 27 KB. From `llama.local`, throughput stopped at about 1,930 ops/s, about 52 MB/s (about 420 Mbit/s), at both 100 and 1,000 clients. The first version of this report called that the server's egress limit. It wasn't: from GCP the same instance delivers 14,843 ops/s at 1,000 clients, about 402 MB/s. 10 clients reach 1,105 ops/s from `llama.local`.
- **p7 (insert) scales best**, 135 to 30,357 ops/s, because there is no read-before-write and no lock cycle. At 1,000 clients the table grew to 18.2 million rows (3.3 GB data, 1.3 GB index) in 10 minutes.
- **Errors: 10 in about 247 million operations.** All 10 are in the p4 run at 1,000 clients (lost connections). Everything else is error-free.

## Summary grid

Throughput in ops/s, then mean service time in ms.

| Mix | 1 client | 10 clients | 100 clients | 1,000 clients |
|---|---:|---:|---:|---:|
| mix01 p1 peek | 406 / 2.5 | 3,999 / 2.3 | 39,261 / 2.3 | 61,360 / 14.4 |
| mix02 p2 upsert | 65 / 15.5 | 525 / 18.4 | 3,985 / 23.9 | 13,401 / 67.4 |
| mix03 p3 generic | 459 / 2.2 | 3,737 / 2.5 | 38,919 / 2.3 | 52,057 / 17.0 |
| mix04 p4 scan | 101 / 9.9 | 1,105 / 8.6 | 1,931 / 50.7 | 1,925 / 506* |
| mix05 p5 alt-key, locked | 50 / 20.0 | 427 / 22.7 | 3,619 / 26.5 | 10,339 / 88.0 |
| mix07 p7 insert | 135 / 7.4 | 777 / 12.2 | 5,407 / 17.3 | 30,357 / 29.3 |
| mix08 p1 49 / p2 49 / p4 2 | 112 / 9.0 | 948 / 10.1 | 7,329 / 12.8 | 19,983 / 44.9 |
| mix09 p1 33 / p2 33 / p3 33 | 166 / 6.0 | 1,133 / 8.4 | 9,881 / 9.4 | 24,669 / 36.2 |
| mix10 p1 49 / p5 49 / p4 2 | 80 / 12.5 | 795 / 12.0 | 6,741 / 14.0 | 16,610 / 54.2 |
| mix11 p1 33 / p5 33 / p3 33 | 111 / 9.0 | 1,173 / 8.1 | 9,072 / 10.2 | 21,253 / 42.2 |
| mix12 p1 7 / p2 45 / p5 45 / p4 3 (realistic) | 47 / 21.1 | 511 / 18.9 | 4,778 / 19.8 | 11,904 / 76.1 |

\* Completed with 10 errors out of 1.18 million operations (see "Run quality").

## Reading the numbers

**The mixes are ordered by their slowest pattern.** In a mix, throughput is set by the average cost of an operation. Mix 12 is 90% locked cycles and mix 9 has one locked pattern in three, so mix 12 is about twice as slow as mix 9 at every scale. The per-pattern latencies inside the mixes match the single-pattern runs (p1 about 2.4 ms, p2 15 to 23 ms, p5 21 to 26 ms, p4 8 ms at up to 100 clients), so a mix behaves like the weighted sum of its parts.

**The step from 100 to 1,000 clients is where things change.** Mean latency of a plain p1 read goes from 2.3 ms to 14.4 ms, and the lock patterns from about 25 ms to 70 to 120 ms. Something is saturated. The GCP re-run shows part of it was the load generator: with the same 1,000 clients spread over five VMs, every mix is about 45% faster and p1 latency falls from 14.4 to 10.6 ms. It did not go back to the 2.3 ms of the 100-client run, so the instance (or the shared network path to it) is also close to its limit at 1,000 clients. This test cannot separate those two.

**p4 saturated earlier than anything else, because of the link.** The server sent 31.3 GB during the 100-client run and 32.1 GB during the 1,000-client run from `llama.local` (from the server's `Bytes_sent` before and after), about 52 MB/s in both, so 1,000 clients on a link that already carried 100 clients' worth of traffic just queued. The GCP re-run shows this was a limit of that link: the server sent 241 GB in 10 minutes there, about 402 MB/s.

**Tail latency at 1,000 clients is long.** The maxima of 7 to 29 seconds in several runs (p3, p5, p7, mix10) are single operations stalled behind connection or TLS work at startup. They show in `max` but not in p99.9, which stays under 340 ms for everything except p4.

**Mix 08 and mix 10 contain 2% scans, and the scans are visible.** At 1,000 clients p4 costs 15 ms inside those mixes against 8 ms at 100 clients. The mixes still scale 2.5 to 2.7 times between 100 and 1,000 clients, since only 2% of operations are scans.

## Per-mix detail

Latency is the service time of the whole mix in milliseconds. "vs previous" is the throughput ratio to the previous scale (10 times the clients would be 10.0x).

**mix01: p1 peek** (`p1=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 406 |  | 2.5 | 2.4 | 3.4 | 3.9 | 6.0 | 0 |  |
| 10 | 3,999 | 9.9x | 2.3 | 2.4 | 3.7 | 4.2 | 214 | 0 |  |
| 100 | 39,261 | 9.8x | 2.3 | 2.4 | 3.4 | 3.9 | 421 | 0 |  |
| 1,000 | 61,360 | 1.6x | 14.4 | 13.6 | 92.3 | 168 | 1,251 | 0 | retry |

**mix02: p2 upsert** (`p2=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 65 |  | 15.5 | 15.7 | 21.0 | 21.0 | 228 | 0 |  |
| 10 | 525 | 8.1x | 18.4 | 18.9 | 25.2 | 29.4 | 87.0 | 0 |  |
| 100 | 3,985 | 7.6x | 23.9 | 25.2 | 31.5 | 41.9 | 245 | 0 |  |
| 1,000 | 13,401 | 3.4x | 67.4 | 66.7 | 168 | 302 | 761 | 0 |  |

**mix03: p3 generic** (`p3=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 459 |  | 2.2 | 2.4 | 3.1 | 3.7 | 45.6 | 0 |  |
| 10 | 3,737 | 8.1x | 2.5 | 2.6 | 3.4 | 3.9 | 6.2 | 0 |  |
| 100 | 38,919 | 10.4x | 2.3 | 2.4 | 3.4 | 3.7 | 214 | 0 |  |
| 1,000 | 52,057 | 1.3x | 17.0 | 15.7 | 109 | 201 | 28,701 | 0 |  |

**mix04: p4 scan** (`p4=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 101 |  | 9.9 | 10.5 | 11.5 | 12.6 | 224 | 0 |  |
| 10 | 1,105 | 10.9x | 8.6 | 9.4 | 11.5 | 11.5 | 222 | 0 |  |
| 100 | 1,931 | 1.7x | 50.7 | 50.3 | 67.1 | 67.1 | 1,793 | 0 |  |
| 1,000 | 1,925 | 1.0x | 506 | 339 | 3,758 | 23,622 | 83,230 | 10 | with errors |

**mix05: p5 alt-key, locked** (`p5=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 50 |  | 20.0 | 21.0 | 25.2 | 25.2 | 26.7 | 0 |  |
| 10 | 427 | 8.5x | 22.7 | 23.1 | 29.4 | 31.5 | 237 | 0 |  |
| 100 | 3,619 | 8.5x | 26.5 | 27.3 | 33.6 | 46.1 | 243 | 0 |  |
| 1,000 | 10,339 | 2.9x | 88.0 | 83.9 | 201 | 336 | 7,211 | 0 | retry |

**mix07: p7 insert** (`p7=1`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 135 |  | 7.4 | 7.3 | 10.5 | 11.5 | 18.3 | 0 |  |
| 10 | 777 | 5.8x | 12.2 | 12.6 | 18.9 | 21.0 | 227 | 0 |  |
| 100 | 5,407 | 7.0x | 17.3 | 18.9 | 21.0 | 23.1 | 244 | 0 |  |
| 1,000 | 30,357 | 5.6x | 29.3 | 29.4 | 62.9 | 101 | 7,474 | 0 |  |

**mix08: p1 49 / p2 49 / p4 2** (`p1=49,p2=49,p4=2`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 112 |  | 9.0 | 7.9 | 18.9 | 21.0 | 25.1 | 0 |  |
| 10 | 948 | 8.5x | 10.1 | 7.3 | 25.2 | 27.3 | 208 | 0 |  |
| 100 | 7,329 | 7.7x | 12.8 | 7.9 | 29.4 | 33.6 | 13,853 | 0 |  |
| 1,000 | 19,983 | 2.7x | 44.9 | 17.4 | 168 | 302 | 880 | 0 |  |

**mix09: p1 33 / p2 33 / p3 33** (`p1=33,p2=33,p3=33`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 166 |  | 6.0 | 2.4 | 16.8 | 18.9 | 24.9 | 0 |  |
| 10 | 1,133 | 6.8x | 8.4 | 3.1 | 25.2 | 29.4 | 231 | 0 |  |
| 100 | 9,881 | 8.7x | 9.4 | 2.9 | 29.4 | 31.5 | 250 | 0 |  |
| 1,000 | 24,669 | 2.5x | 36.2 | 5.2 | 185 | 302 | 776 | 0 |  |

**mix10: p1 49 / p5 49 / p4 2** (`p1=49,p5=49,p4=2`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 80 |  | 12.5 | 11.5 | 25.2 | 27.3 | 219 | 0 |  |
| 10 | 795 | 9.9x | 12.0 | 9.4 | 29.4 | 31.5 | 234 | 0 |  |
| 100 | 6,741 | 8.5x | 14.0 | 7.9 | 31.5 | 41.9 | 238 | 0 |  |
| 1,000 | 16,610 | 2.5x | 54.2 | 18.9 | 201 | 336 | 28,787 | 0 |  |

**mix11: p1 33 / p5 33 / p3 33** (`p1=33,p5=33,p3=33`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 111 |  | 9.0 | 3.1 | 25.2 | 25.2 | 214 | 0 |  |
| 10 | 1,173 | 10.6x | 8.1 | 2.6 | 25.2 | 29.4 | 230 | 0 |  |
| 100 | 9,072 | 7.7x | 10.2 | 2.9 | 31.5 | 37.7 | 553 | 0 |  |
| 1,000 | 21,253 | 2.3x | 42.2 | 5.6 | 218 | 336 | 1,062 | 0 | retry |

**mix12: p1 7 / p2 45 / p5 45 / p4 3 (realistic)** (`p1=7,p2=45,p5=45,p4=3`)

| Clients | ops/s | vs previous | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors | note |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1 | 47 |  | 21.1 | 23.1 | 29.4 | 46.1 | 132 | 0 |  |
| 10 | 511 | 10.8x | 18.9 | 21.0 | 29.4 | 31.5 | 37.3 | 0 |  |
| 100 | 4,778 | 9.4x | 19.8 | 23.1 | 31.5 | 37.7 | 235 | 0 |  |
| 1,000 | 11,904 | 2.5x | 76.1 | 83.9 | 201 | 336 | 931 | 0 | retry |

#### Mean latency per pattern inside the mixed runs (ms)

| Mix | Clients | p1 | p2 | p3 | p4 | p5 |
|---|---:|---:|---:|---:|---:|---:|
| mix08 | 1 | 2.5 | 15.4 |  | 7.9 |  |
| mix08 | 10 | 2.4 | 17.8 |  | 7.5 |  |
| mix08 | 100 | 2.4 | 23.3 |  | 7.7 |  |
| mix08 | 1,000 | 4.1 | 86.8 |  | 14.9 |  |
| mix09 | 1 | 2.1 | 13.6 | 2.2 |  |  |
| mix09 | 10 | 2.9 | 19.3 | 2.9 |  |  |
| mix09 | 100 | 2.4 | 23.3 | 2.4 |  |  |
| mix09 | 1,000 | 4.3 | 100 | 4.5 |  |  |
| mix10 | 1 | 3.3 |  |  | 10.3 | 21.6 |
| mix10 | 10 | 2.8 |  |  | 8.5 | 21.4 |
| mix10 | 100 | 2.4 |  |  | 7.8 | 25.8 |
| mix10 | 1,000 | 4.2 |  |  | 15.7 | 106 |
| mix11 | 1 | 3.1 |  | 3.1 |  | 20.8 |
| mix11 | 10 | 2.4 |  | 2.4 |  | 19.7 |
| mix11 | 100 | 2.4 |  | 2.4 |  | 25.8 |
| mix11 | 1,000 | 4.4 |  | 4.5 |  | 117 |
| mix12 | 1 | 3.9 | 20.8 |  | 11.6 | 24.7 |
| mix12 | 10 | 2.7 | 19.2 |  | 8.3 | 21.8 |
| mix12 | 100 | 2.4 | 20.3 |  | 7.9 | 22.8 |
| mix12 | 1,000 | 3.8 | 81.2 |  | 14.8 | 86.4 |

## Re-run of the 1,000-client runs from GCP

The 1,000-client runs had needed retries and had one run with errors, caused by the load generator and the timeouts, so they were repeated with the load generated from GCP.

| | |
|---|---|
| Load generators | 5 Compute Engine VMs (n2-standard-4), europe-west2-a, each running 2 pods of 100 clients, Debian 12 with Docker, the same `wlib-mbe-sql:cloud-opt` image |
| Network | About 0.6 to 1.2 ms TCP connect time to the instance (2.4 ms from `llama.local`). The instance's IP allowlist needed the five VM addresses. |
| Pod start | Staggered: 2 s between VMs, 8 s between a VM's first and second pod, so the TLS handshakes do not all arrive at once. For mix04 all ten pods were started in one burst (see below). |
| Everything else | Identical to the `llama.local` runs: 10,000-row table recreated before each run, 600 s, `--p5-lock direct`, same server and settings |
| Run | 3 December 2026, 10:58 to 13:50, then the VMs and their IPs and firewall rule were deleted |

**All 11 mixes ran at 1,000 clients with 0 errors.** Ten ran clean on the first attempt with no retries. The comparison with the `llama.local` runs:

| Mix | llama.local ops/s | GCP ops/s | change | llama mean ms | GCP mean ms | GCP p99 ms | GCP p99.9 ms | GCP max ms | GCP errors |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| mix01 p1 peek | 61,360 | 94,148 | 1.53x | 14.4 | 10.6 | 75.5 | 151 | 349 | 0 |
| mix02 p2 upsert | 13,401 | 19,662 | 1.47x | 67.4 | 50.8 | 109 | 151 | 470 | 0 |
| mix03 p3 generic | 52,057 | 76,324 | 1.47x | 17.0 | 13.1 | 92.3 | 185 | 410 | 0 |
| mix04 p4 scan | 1,925 | 14,843 | 7.71x | 506 | 67.3 | 403 | 537 | 1,199 | 0 |
| mix05 p5 alt-key, locked | 10,339 | 15,073 | 1.46x | 88.0 | 66.3 | 151 | 201 | 373 | 0 |
| mix07 p7 insert | 30,357 | 42,484 | 1.40x | 29.3 | 23.5 | 50.3 | 83.9 | 279 | 0 |
| mix08 p1 49 / p2 49 / p4 2 | 19,983 | 29,139 | 1.46x | 44.9 | 34.3 | 126 | 168 | 388 | 0 |
| mix09 p1 33 / p2 33 / p3 33 | 24,669 | 35,624 | 1.44x | 36.2 | 28.1 | 134 | 185 | 535 | 0 |
| mix10 p1 49 / p5 49 / p4 2 | 16,610 | 24,359 | 1.47x | 54.2 | 41.0 | 151 | 201 | 469 | 0 |
| mix11 p1 33 / p5 33 / p3 33 | 21,253 | 30,471 | 1.43x | 42.2 | 32.8 | 168 | 218 | 542 | 0 |
| mix12 p1 7 / p2 45 / p5 45 / p4 3 (realistic) | 11,904 | 17,448 | 1.47x | 76.1 | 57.3 | 126 | 185 | 387 | 0 |

**Throughput is 40 to 53% higher on every mix except p4**, and mean latency is 20 to 30% lower. p99 and p99.9 are lower too. The ranking of the mixes did not change.

**p4 is 7.7 times faster (14,843 against 1,925 ops/s)** and the mean latency falls from 506 ms to 67 ms. The server's `Bytes_sent` rose by 241 GB over the run, about 402 MB/s, so the scan result volume that capped the `llama.local` run was not a limit of the database. Whether the instance has a limit nearby was not tested.

**mix04 needed a different start.** With the staggered start it failed twice on GCP as well, with pods 9 and 10 (the last to start) logging `Can't connect to server (115)`, the 5 s connect timeout. The earlier pods were already scanning and using the network when those pods tried to connect. Starting all ten pods in one burst fixed it: the handshakes finish before the scan traffic builds up, and the run was clean first time. This is a workaround for the connect timeout I added to `my.c`, not a fix. See the suggestion to make the timeouts configurable below.

**What this does not show.** It is a single run per mix (the `llama.local` caveats about repeats still apply). The VMs are in the same area as the instance, so these numbers include almost no network distance, and are the better estimate of what the database and the build can do. The `llama.local` runs are the better estimate of a client further away.

## Run quality (`llama.local` runs)

43 of the 44 runs completed cleanly on the first or second attempt with every pod exiting 0 and zero errors. The exceptions are all at 1,000 clients and are marked in the tables.

| Run | What happened | Status |
|---|---|---|
| `c1000_mix01`, `mix05`, `mix11`, `mix12` | One pod of ten exited 1 (a client could not connect). The runner discarded the run and repeated it after 30 s. | Retry was clean; the numbers are from the retry |
| `c1000_mix04` | Both attempts: 2 to 4 of the 10 pods exited 1 (a lost connection, 10 operations of 1.2 million). All 10 pods still wrote results. | Reported as completed with 10 errors. The CSV is attempt 2. |

I missed the `c1000_mix04` double failure when giving live status updates after each run, because my status check only counted the lines "done" and "FAILED". I only picked it up on the next check and told you then.

**The failures are largely caused by timeouts that I added to `my.c`.**

- **5 s connect timeout.** 1,000 clients start at once, so there are about 1,000 TLS handshakes at the same moment, and a few take longer than 5 s. The pod exits 1 with no CSV. The original `my.c` has no connect timeout and would have waited.
- **60 s read timeout.** In the p4 run at 1,000 clients the link is saturated (see above), and a few reads wait longer than 60 s, giving the 10 lost connections.

The GCP re-run confirms this. Moving the load closer removed the read timeouts (the p4 run no longer saturates anything), but a connect timeout still hit mix04 when the pods were staggered. A retry is not a fix, and both timeouts should be configurable (or the connect should retry once) before this build is used with a large number of clients starting together. This is a suggestion, not something I have changed in `my.c`.

## Caveats

- **One run per cell.** No repeats, so run-to-run noise is unknown. Differences of a few percent should not be read as real.
- **Optimised build only.** There is no comparison with the original `my.c` in this matrix. The original build cannot complete the p4 run, so a like-for-like matrix is not possible (see `CLOUD-REPORT.md` and `REPORT.md` for the A/B at 10 clients). The cause of the original build's p4 failure (`errno 2008` then `2014` after about 5 min 50 s) is still unidentified.
- **Small table.** 10,000 rows at the start of every run. A realistic data set would not fit in the buffer pool in the same way. The insert runs grow the table well beyond this (3.2 million rows at 100 clients, 18.2 million at 1,000).
- **Load from `llama.local`.** About 2.4 ms round trip, so p1 is dominated by the network. A client closer to or farther from the instance would shift every latency by the difference. The 10 pods share one host. The 1,000-client runs were repeated from GCP (about 1 ms away, 5 VMs) and are reported above.
- **GCP runs.** One run per mix. The VMs' public IPs were allowlisted on the instance for the test and have been deleted. Pod start times differ by up to about 30 s within a run, so the first seconds of a run have fewer clients active.
- **Shared managed instance.** Other tenants or background work on the instance are not visible to me.
- **`max_connections` raised to 2000** for this test (it was 58). The server peaked at 1,003 connections.
- **TLS patch with certificate verification off.** The account is `REQUIRE SSL` and connector 3.2.6 does not use TLS by default, so a benchmark-only patch turns it on when `WMBE_MYSQL_SSL=1`. The repo's `my.c` is unchanged.
- **p6 skipped** (it does not exist in the analysis), so 44 runs and not 48.

## Files

- `matrix-results/` holds one CSV per run (`c<clients>_mix<nn>.csv`), the server counter snapshots taken before and after each run (`status/`), `run.log`, `c1000_mix04.NOTE` and `tables.md`. Pod CSVs are merged by `combine.py` (counters summed, mean and p50 weighted, p99/p99.9/max taken as the worst pod's, so the 1,000-client tail is conservative).
- `gcp-results/` holds the GCP re-run: one CSV per mix at 1,000 clients, counter snapshots, `run.log` (which includes the mix04 rerun) and `tables.md`. `run_gcp.sh` is the runner that drove the five VMs over ssh. The credentials come from the environment and are not in the files.
- `run_matrix.sh` is the runner (resumable, fresh table per run, retry once). `matrix_tables.py` generates the tables above.
- Hostname, user and password are not recorded anywhere in these files.
