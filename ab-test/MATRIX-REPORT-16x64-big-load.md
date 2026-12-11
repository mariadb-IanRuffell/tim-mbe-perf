# Enscribe performance test: 1,000 clients against MariaDB cloud (sky-16x64), 10 million rows, load generated in GCP

The 11 test mixes from `Enscribe Performance Test.md` at 1,000 client connections, against a MariaDB cloud instance of size sky-16x64 (16 vCPU, 64 GB), on a table of 10 million rows. The load generators were five large Google Cloud VMs (16 vCPU each, europe-west2) chosen so that the load generators are not the limit: their CPU stayed between 11% and 25%. Each mix ran for 10 minutes after a 1-minute ramp-up, once. This report covers the 1,000-client scale only.

| | |
|---|---|
| Server | MariaDB 12.3.3 Enterprise (managed), plan sky-16x64, isolation READ COMMITTED (the build sets it on every session), `innodb_flush_log_at_trx_commit=1`, `autocommit=1` (see "Setup that matters"), `max_connections` 2000 (peak use 1,004), InnoDB buffer pool 45.5 GB |
| Load generators | 5 Compute Engine VMs (n2-standard-16, Debian 12, Docker) in europe-west2-b, each running 2 pods of 100 clients: 10 pods, 1,000 clients. Pods are separate containers with their own `--key-offset`. |
| Network | About 1 ms from the VMs to the instance, over TLS. The five VM addresses were allowlisted on the instance for the test. |
| Build | optimised `my.c` plus the benchmark-only TLS patch (`tls-bench.patch`); certificate verification is off |
| Data | 10,000,000 rows (1.8 GB data, 0.7 GB index) at the start of every run. The whole table fits in the buffer pool. |
| Command per pod | `mbeperf --no-setup -r 10000000 -w 60 -d 600 -j 100 -m <mix> --p5-lock direct --key-offset <n> --csv …` |
| Ramp-up | 60 s per pod, not measured (`-w 60`), then 600 s measured. The server counters are read only over the window in which all ten pods were measuring (about 572 s, because the pods start up to about 28 s apart). |
| Between runs | the table is emptied and loaded again with 10 million rows (about 25 s, with SQL). At the end the scratch database was dropped. |
| Dates | 11 December 2026, 10:06 to 12:21 |

p6 does not exist in the EIR analysis, so there are 11 mixes.

## Result in short

- **All 11 mixes ran at 1,000 clients with 0 errors** (about 445 million measured operations in total) and every lookup found its record.
- **Read patterns are the fastest.** p1 (keyed lookup) reaches 177,110 ops/s and p3 (generic positioning) 142,452 ops/s, at 5.6 and 7.0 ms mean latency.
- **The locked cycles are the slowest.** p2 (upsert) reaches 35,898 ops/s and p5 (alternate key with lock) 27,725 ops/s, at 28 and 36 ms mean. They need 4 and 5 statements per operation including the commit.
- **p4 (scan) moves a lot of data.** Each scan returns about 27 KB, and at 27,011 ops/s the server sent about 725 MB/s (about 5.8 Gbit/s).
- **p7 (insert) reaches 78,009 ops/s** and grew the table from 10 million to 62 million rows (10.6 GB data, 4.3 GB index) in 11 minutes.
- **The realistic mix (mix12: p1 7 / p2 45 / p5 45 / p4 3) reaches 32,316 ops/s** at 30.9 ms mean, p99 59 ms and max 277 ms.
- **The load generators were not the limit in any mix.** Their busiest VM averaged 11% to 25% CPU, with a peak of 28%. The server's CPU peaked at about 60% in these runs, as read from the cloud monitoring dashboard.
- **The mixes with a locked cycle settle at 128,000 to 141,000 statements per second on the server**, and the read mixes at 139,000 to 173,000, although their throughput differs by a factor of five. This test does not identify what sets these ceilings.

![Throughput per mix](img-16x64-big/01-throughput.svg)

## Results per mix

Service time is the time of one whole operation of the mix, in milliseconds. Latencies are from the 600 s measured per pod; p99, p99.9 and max are the worst pod's, so they are conservative.

| Mix | Mix definition | ops/s | mean ms | p50 ms | p99 ms | p99.9 ms | max ms | errors |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| mix01 p1 peek | `p1=1` | 177,110 | 5.6 | 5.8 | 18.9 | 37.7 | 244 | 0 |
| mix02 p2 upsert | `p2=1` | 35,898 | 27.9 | 27.3 | 62.9 | 101 | 310 | 0 |
| mix03 p3 generic | `p3=1` | 142,452 | 7.0 | 7.1 | 25.2 | 50.3 | 266 | 0 |
| mix04 p4 scan | `p4=1` | 27,011 | 37.0 | 37.7 | 151 | 185 | 554 | 0 |
| mix05 p5 alt-key, locked | `p5=1` | 27,725 | 36.1 | 37.7 | 62.9 | 117 | 283 | 0 |
| mix07 p7 insert | `p7=1` | 78,009 | 12.8 | 12.6 | 25.2 | 50.3 | 612 | 0 |
| mix08 p1 49 / p2 49 / p4 2 | `p1=49,p2=49,p4=2` | 54,108 | 18.5 | 7.3 | 54.5 | 83.9 | 264 | 0 |
| mix09 p1 33 / p2 33 / p3 33 | `p1=33,p2=33,p3=33` | 65,418 | 15.3 | 2.4 | 58.7 | 83.9 | 287 | 0 |
| mix10 p1 49 / p5 49 / p4 2 | `p1=49,p5=49,p4=2` | 44,620 | 22.4 | 8.2 | 62.9 | 92.3 | 284 | 0 |
| mix11 p1 33 / p5 33 / p3 33 | `p1=33,p5=33,p3=33` | 56,330 | 17.8 | 2.6 | 67.1 | 83.9 | 282 | 0 |
| mix12 p1 7 / p2 45 / p5 45 / p4 3 (realistic) | `p1=7,p2=45,p5=45,p4=3` | 32,316 | 30.9 | 33.6 | 58.7 | 92.3 | 277 | 0 |

![Latency per mix](img-16x64-big/02-latency.svg)

## Server-side view

Counters read from the server before and after each run (`Questions`, `Bytes_sent`, `Bytes_received`, `Innodb_row_lock_waits`, `Aborted_connects`), divided by the length of the window in which all pods were measuring.

| Mix | ops (millions) | statements/s on the server | statements per op | sent by server MB/s | received by server MB/s | row-lock waits/s | aborted connections |
|---|---:|---:|---:|---:|---:|---:|---:|
| mix01 p1 peek | 106.3 | 172,938 | 1.0 | 32 | 14 | 0 | 21 |
| mix02 p2 upsert | 21.5 | 140,600 | 4.0 | 9 | 12 | 2,125 | 19 |
| mix03 p3 generic | 85.5 | 139,034 | 1.0 | 70 | 7 | 0 | 26 |
| mix04 p4 scan | 16.2 | 80,728 | 3.0 | 725 | 10 | 0 | 31 |
| mix05 p5 alt-key, locked | 16.6 | 135,273 | 5.0 | 13 | 10 | 1,518 | 20 |
| mix07 p7 insert | 46.8 | 76,506 | 1.0 | 4 | 14 | 0 | 19 |
| mix08 p1 49 / p2 49 / p4 2 | 32.5 | 132,595 | 2.5 | 40 | 11 | 635 | 19 |
| mix09 p1 33 / p2 33 / p3 33 | 39.3 | 127,502 | 2.0 | 20 | 10 | 588 | 19 |
| mix10 p1 49 / p5 49 / p4 2 | 26.8 | 130,817 | 3.0 | 38 | 10 | 956 | 19 |
| mix11 p1 33 / p5 33 / p3 33 | 33.8 | 127,990 | 2.4 | 21 | 9 | 627 | 19 |
| mix12 p1 7 / p2 45 / p5 45 / p4 3 (realistic) | 19.4 | 132,844 | 4.2 | 36 | 11 | 1,197 | 19 |

![Statements per second on the server](img-16x64-big/03-statements.svg)

- **Statements per second follows the statement count.** Mixes with more statements per operation complete fewer operations at about the same statement rate: the ordering of the mixes follows the statements per operation. The mixed runs and the locked patterns sit between 127,000 and 141,000 statements per second. The read mixes are higher (139,000 and 173,000), and the scan (p4) and insert (p7) runs lower (81,000 and 77,000), because their statements are large or write-heavy.
- **Row-lock waits** run at 590 to 2,100 per second in the mixes with a locked cycle, and are 0 in the read, scan and insert mixes. This test does not show whether the waits are the reason for the locked patterns' ceiling or only a symptom of it.
- **Network.** The scan run sent about 725 MB/s. No other mix sent more than 70 MB/s.

### Counters seen on the dashboard (mix11, mix12 and mix04)

A live dashboard sampled the server every 5 seconds during the last three mixes. Averages over the window in which all pods were measuring:

| Mix | threads connected | threads running | commits/s | fsyncs/s (data files) | buffer-pool reads from disk/s | row-lock waits in progress (average, highest) |
|---|---:|---:|---:|---:|---:|---|
| mix11 | 1,001 | 771 | 18,343 | 1,236 | 0 | 5.3, 22 |
| mix12 | 1,000 | 793 | 28,533 | 1,442 | 0 | 4.0, 21 |
| mix04 | 1,001 | 277 | 0 | 0 | 0 | 0, 0 |

- **The table is served from memory.** The buffer-pool hit ratio was 100% and no read went to disk.
- **Commits are grouped.** The locked mixes commit 18,000 to 29,000 times per second with about 1,200 to 1,400 fsyncs per second, which is about 15 to 20 commits per counted fsync.
- **Most connections are active.** In the locked mixes about 770 to 790 of the 1,000 connections were running a statement at any moment, on a server with 16 vCPU. This test does not show what those threads were waiting for.

![Server counters during mix11, mix12 and mix04](img-16x64-big/06-timeline.svg)

The figure shows the three mixes with the ramp-up and the table reload in grey. Row-lock waits climb over the first minutes of mix11 and mix12 and then level off. The reason is not known.

## Mean latency per pattern inside the mixed runs (ms)

| Mix | p1 | p2 | p3 | p4 | p5 |
|---|---:|---:|---:|---:|---:|
| mix08 | 1.9 | 35.5 |  | 7.2 |  |
| mix09 | 2.1 | 41.7 | 2.1 |  |  |
| mix10 | 2.0 |  |  | 7.6 | 43.4 |
| mix11 | 2.2 |  | 2.3 |  | 48.8 |
| mix12 | 1.8 | 32.9 |  | 6.9 | 35.1 |

![Mean latency per pattern inside the mixed runs](img-16x64-big/05-pattern-latency.svg)

Inside the mixes, p1 and p3 cost about 2 ms, p4 about 7 ms and the locked patterns 33 to 49 ms (p2 33 to 42 ms, p5 35 to 49 ms). The same patterns run alone cost more for p1 (5.6 ms) and p3 (7.0 ms) than they do inside a mix, because 1,000 clients all issuing reads send far more statements than the same clients spending most of their time waiting on locked cycles. The latency of a read therefore depends on what else is running, and the mixed runs are the better guide to the cost of one operation.

## What limits each mix

The load generators' CPU was recorded on each VM every 5 seconds, and is shown here over the measuring window.

| Mix | busiest VM, average CPU | highest 5 s sample on any VM |
|---|---:|---:|
| mix01 p1 peek | 23% | 25% |
| mix02 p2 upsert | 16% | 20% |
| mix03 p3 generic | 20% | 23% |
| mix04 p4 scan | 25% | 28% |
| mix05 p5 alt-key | 15% | 18% |
| mix07 p7 insert | 11% | 13% |
| mix08 | 16% | 19% |
| mix09 | 15% | 18% |
| mix10 | 15% | 18% |
| mix11 | 15% | 17% |
| mix12 | 16% | 18% |

![Load-generator CPU](img-16x64-big/04-load-cpu.svg)

- **The load generators did not limit any mix.** No VM went above 28% CPU. The results are what the server and the connection path allow, not what the clients can generate.
- **The server's CPU was not saturated.** It peaked at about 60% in these runs, as read from the cloud monitoring dashboard by the person running the test. The harness does not record it. The ceilings in "Server-side view" are therefore not a CPU limit.
- **The scan (p4) coincides with a network figure.** Its 725 MB/s is about 5.8 Gbit/s sent, with the server's statement rate well below the other mixes (81,000 statements per second). That fits a network limit on the server side, but this test did not check it.
- **What limits the other mixes is not established.** Candidates, none tested here, are the number of threads running at the same moment (about 790 on 16 vCPU in the locked mixes), the packet rate on the server's network path, and waiting on row locks and commits.

## Run quality

Every pod of every mix exited 0, with 0 errors and no misses on lookups.

- **Start of the pods.** Ten of the mixes started their pods in a staggered way (2 s between VMs, 8 s between a VM's first and second pod) to avoid 1,000 TLS handshakes at the same moment. mix04 (p4 scan) started all ten pods at once, because scans saturate the network and pods that connect late can hit the 5 s connect timeout while earlier pods are already scanning. For that reason the server counters for mix04 cover a 596 s window, against about 572 s for the others.
- **Connect timeout.** The 5 s connect timeout and the 60 s read timeout are built into the optimised `my.c`. They should be configurable (or the connect retried once) before this build is used with many clients that start at different times. This is a suggestion; I have not changed `my.c`.
- **Aborted connections.** The server counted 19 to 31 aborted connections per run, while the pods exited cleanly with 0 errors. The cause is not known.

## Setup that matters

- **`autocommit` must be on at the server.** `my.c` assumes connections start in autocommit mode. With `autocommit=0` as the server default, the benchmark loader's inserts are never committed and are rolled back when it disconnects, so the table looks empty and every lookup misses. The server default was `autocommit=1` for these runs, and every lookup found its record in every mix.
- **Loading 10 million rows.** The benchmark's own loader writes about 700 rows per second (about 4 hours for 10 million). The table was therefore loaded with SQL (`INSERT … SELECT` from the `seq_` tables, 1 million rows per statement, ten statements in parallel, about 25 s). The rows are identical to the loader's: on a 10,000-row table the checksum of all rows from the SQL load matched the checksum of the loader's rows.
- **The pods' keys.** All pods read and update the same 10 million rows. `--key-offset` separates only the new records that p2 and p7 create.

## Caveats

- **1,000 clients only.** The test matrix also asks for 1, 10 and 100 clients, and those are not covered here.
- **One run per mix.** No repeats, so run-to-run noise is unknown. Differences of a few percent should not be read as real.
- **Optimised build only.** There is no comparison with the original `my.c`.
- **Table size.** The runs start with 10 million rows. The table grew to 14.7 million rows in mix02 and to 62 million in the insert run, and later mixes started again from 10 million.
- **Pod windows differ.** Each pod measures its own 600 s, which start up to about 28 s apart. The sum of the pods' rates is reported as the total, and the server counters use the common window, so the two are not over exactly the same seconds.
- **Short network distance.** The VMs are about 1 ms from the instance, so the latencies include very little network time. A client further away would add its round trip to every statement, and more for the patterns with more statements.
- **Shared managed instance.** Other tenants or background work on the instance are not visible to me.
- **Server CPU** was read from the cloud dashboard by the person running the test, not recorded by the harness. I did not see what the plan includes beyond its name (sky-16x64).
- **Dashboard samples** (the three-mix table and the figure) are 5 s samples, with 1 s timestamps, so single samples are noisy; the figure shows 30 s averages. The dashboard did not run during the first eight mixes.
- **TLS patch with certificate verification off.** The account is `REQUIRE SSL` and connector 3.2.6 does not use TLS by default, so a benchmark-only patch turns it on when `WMBE_MYSQL_SSL=1`. The repo's `my.c` is unchanged.
- **Cleanup.** The load-generator VMs were stopped after the run, and their VM addresses were allowlisted on the instance for the test. The scratch database was dropped.
- **p6 skipped** (it does not exist in the analysis).

## Files

- `gcp-16x64-big/` holds one CSV per mix (`c1000_mix<nn>.csv`), the server counter snapshots taken before and after each run and the measuring window of each (`status/`), the load-VM CPU samples (`logs/*_cpu_vm*.txt`), the pod logs, `run.log` and the dashboard samples (`dashboard-data/data.json`). The pod CSVs are merged by `combine.py` (counters summed, mean and p50 weighted, p99, p99.9 and max taken as the worst pod's).
- `run_gcp.sh` drives the VMs over ssh (resumable, fresh table per run, one retry). This run used `ROWS=10000000 BULKLOAD=1 WARMUP=60 DURATION=600`. The credentials come from the environment and are not in any file.
- `make_charts_16x64.py` draws the figures in `img-16x64-big/` from the results directory.
- `dashboard/` holds the live dashboard (load-VM CPU, memory and network, and the server counters) that ran during the last three mixes.
- Hostname, user and password are not recorded in these files.
