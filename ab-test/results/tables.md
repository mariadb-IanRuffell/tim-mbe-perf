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
