# Changelog

All four repos (this superproject and its three submodules) are versioned together.

## v0.1.0 (2026-12-25)

First release: an end-to-end Go → C++ → Python pipeline over GH Archive, Bluesky Jetstream,
Wikimedia EventStreams and USGS.

### Pipeline
- Go fetcher (stdlib only). It has a worker pool with per-source rate limits, retries with
  backoff, ETags, a disk guard (20 GB budget, 10 GB free floor), and wire-byte metrics. Streams
  are SSE plus a hand-rolled WebSocket client, with resumable cursors.
- Jetstream `max_replay` (default 1 h in `pipeline.toml`) caps how far back a stale cursor resumes.
  A stream session that delivered events resets the reconnect backoff.
- C++ encoder (simdjson On-Demand, libdeflate, zstd). It has the GH Archive hybrid layout (20 typed
  columns plus the raw payload as zstd, 8.8× smaller than JSON), a generic flatten byte-compatible
  with the Python reference, stream dedupe by payload hash, and per-source retention.
- Python supervisor, zero-copy `mmap` segment reader, reference encoder, and Streamlit dashboard
  with GH Archive analytics.

### Segment format (`contracts/FORMAT.md`)
- Generic segments spill columns present in < 5% of rows into one `_extra` JSON column, and zstd-compress
  STR columns holding ≥ 4 KiB of text. Live stream segments went from 3.8× to 0.38× the raw JSON.
- All-null columns are no longer stored. Readers rebuild spilled columns on request
  (`Segment.to_pandas(columns=[…])`) and cache decompressed text in a bounded LRU.

### Tooling
- `polyglot bench` (frozen corpus: the 2025-06-04 day), `polyglot soak` / `soak-report`. The
  report separates cursor catch-up from live operation.
- CI: GitHub Actions for each repo (C++ via lilim: GCC + Clang, clang-format, clang-tidy).

### Validation
- 6 h live soak (old format) and 2 h validation soak (this release): PASS. 0 restarts, failures or bad lines;
  stream freshness p95 ≈ 6 s; retention holds caps. valgrind reports no leaks in either encoder path, and stream
  encoding holds a flat RSS over 3,450 repeated chunks.
- Dashboard data panel capped at the newest ~50k rows. Viewing a 2 GB source used to OOM the process.

### Known limitations
- The encoder's RSS steps up after GH Archive hourly batches (glibc high-water mark, ~30 MB/h early on, bounded
  by the largest hour). A `malloc_trim` after GH chunks could return it.
- Linux only. No segment compaction. Bad input is handled differently by the C++ encoder (skips lines) and the Python one (quarantines the chunk).
