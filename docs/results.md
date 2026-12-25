# Results

Everything was measured on one machine: 16 cores (AVX2), 31 GB RAM, and an ~11 MB/s link.

## Encoder throughput (frozen corpus)

The benchmark corpus is the full GH Archive day **2025-06-04**: 24 hourly files, 2.38 GB gzip, **15.04 GB of raw
JSON** and 3.6M events. It's frozen because GH Archive volume dropped 15–40× in late 2025.

| implementation | throughput (raw JSON) | output vs JSON | peak RSS |
|---|---|---|---|
| Python reference (2 h of the day) | 10.9 MB/s | 1.7× larger | — |
| C++ generic flatten (2 h) | 206 MB/s | 1.7× larger | 4.1 GB |
| **C++ hybrid, 4 threads (full day)** | **1.17 GB/s** (12.9 s) | **8.8× smaller** (1.72 GB) | 3.4 GB |
| C++ hybrid, 8 threads | 1.77 GB/s (8.5 s) | 8.8× smaller | 6.5 GB |

The network delivers ~80 MB/s of decompressed JSON at best, so at 4 threads the encoder has ~15× headroom.

## Live stream storage

Generic segments for the live streams, before and after the sparse spill and text compression:

| 40 s live sample | before | after |
|---|---|---|
| Jetstream | 14.2 MB | 2.98 MB (4.8× smaller) |
| Wikimedia | 1.37 MB | 0.61 MB (2.25× smaller) |
| total vs raw JSON | 1.64× | **0.38×** |
| full read of every row | 438 ms | 95 ms |

Over the 2 h validation soak, 2.73 GB of raw JSON became **0.97 GB** of segments (0.36×).

## Live soaks

| | soak 3 | validation soak |
|---|---|---|
| duration | 6 h | 2 h |
| encoder build | previous format | v0.1.0 |
| restarts / failures / bad lines | 0 / 0 / 0 | 0 / 0 / 0 |
| freshness p50 / p95, Jetstream | 3.0 / 6.1 s | 3.6 / 5.6 s |
| freshness p50 / p95, Wikimedia | 2.6 / 6.2 s | 3.3 / 6.2 s |
| staging backlog (max) | 1 chunk | 1 chunk |
| verdict | PASS | PASS |

Soak 3 also covered real-world trouble, and the pipeline recovered without intervention:

* **Resume after downtime:** both streams started 1.2–1.3 h behind and caught up within ~3 min.
* **A 2-minute local network outage** (DNS timeouts): both streams reconnected and replayed the gap with no data loss.
* **Wikimedia resets its stream every ~15 min.** Each time the fetcher reconnects in about 1 s.
* **Retention:** Jetstream held at its 2 GB cap and Wikimedia at 0.5 GB for hours.

**Memory.** The encoder's 6 h live slope was +1.8 MB/h. valgrind shows every allocation freed on both
layouts, and a fixed repeat workload (3,450 chunks with retention on) holds RSS flat at 52–66 MB. The steps seen
live come right after each GH Archive hourly batch: glibc keeps that high-water mark.

## End-to-end freshness

Freshness is measured from receipt to queryable segment. It's dominated by the 5 s stream rotation: p95 is about 6 s
for both streams. GH Archive publishes hourly, so its "freshness" is up to an hour by design.
