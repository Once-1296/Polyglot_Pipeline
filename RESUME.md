# Polyglot Pipeline: resume description

Links: [code](https://github.com/Once-1296/Polyglot_Pipeline) · [docs](https://once-1296.github.io/Polyglot_Pipeline/)

## One line

**Polyglot Pipeline:** a Go → C++ → Python data pipeline that ingests GitHub, Bluesky, Wikipedia and USGS
event streams into a zero-copy columnar format at 1.17 GB/s, with a live Streamlit dashboard.

## Short paragraph

Designed and built a three-process data pipeline in which each language does what it's best at. A
dependency-free **Go** fetcher handles concurrent HTTP polling and WebSocket/SSE streams with resumable cursors. A
**C++20** encoder (simdjson, zstd) writes immutable columnar segments. A **Python** orchestrator supervises the
processes, reads the segments zero-copy via `mmap`, and serves a Streamlit dashboard. The processes communicate
through a documented, tested file contract (atomic publish, at-least-once delivery, content-hash dedupe), so each
part can be swapped or benchmarked on its own.

## Bullets (pick 3–4)

- Built a **Go → C++ → Python** ingestion pipeline over 4 live sources (GH Archive, Bluesky Jetstream, Wikimedia,
  USGS), connected by a versioned binary file contract with atomic publish and `mmap`-safe immutable segments.
- Wrote a **C++20 simdjson encoder** that processes **1.17 GB/s** of raw JSON (1.77 GB/s on 8 threads): **19×** a pure-Python
  encoder on the same layout, and over 100× with a hybrid layout that is **8.8× smaller** than the source JSON.
- Cut live-stream storage from **3.8× to 0.36×** the raw JSON by spilling sparse columns into a compressed JSON
  column and zstd-compressing text, byte-identical across the C++ and Python encoders.
- Implemented a **stdlib-only Go fetcher**: worker pool with rate limits and backoff, a hand-rolled RFC 6455
  WebSocket client, resumable stream cursors with a replay cap, and a disk-budget guard.
- Built a **Python supervisor and zero-copy reader** (numpy views over `mmap`, a bounded LRU for compressed text)
  and a Streamlit dashboard with live throughput, lag and GH Archive analytics over 3.6M events.
- Validated it with **6 h and 2 h live soak tests**: 0 restarts, ~6 s p95 end-to-end freshness, automatic recovery
  from network outages, and valgrind-clean memory. CI (GitHub Actions) covers all three languages.

## Shorter bullets (for tight layouts)

- Go/C++/Python data pipeline: 1.17 GB/s JSON → columnar encoder (simdjson, zstd), 8.8× compression.
- Zero-copy `mmap` reader and Streamlit dashboard; ~6 s p95 freshness on live Bluesky/Wikipedia streams.
- Soak-tested live for 6 h + 2 h (0 restarts, valgrind-clean); CI across Go, C++ (GCC/Clang) and Python.

## Stack

Go · C++20 (simdjson, zstd, libdeflate, CMake, Conan, Catch2) · Python (numpy, pandas, Streamlit, uv) ·
GitHub Actions · MkDocs
