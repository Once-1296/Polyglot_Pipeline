# C++ encoder

**Repo:** [`Once-1296/json_encoder_cpp`](https://github.com/Once-1296/json_encoder_cpp). It's C++20, built with CMake and
Conan through lilim, and uses simdjson, libdeflate, zstd and Catch2.

C++ fits here because this is the one CPU-bound stage. The goal was to turn JSON into a compact, query-ready
layout faster than the network could ever deliver it.

```
json_encoder_cli --staging DIR --segments DIR [--watch] [--threads N]
                 [--retention-gb GB] [--retention SRC=GB]... [--profile auto|generic]
```

## Pipeline inside the encoder

1. **Load:** read a chunk, gunzipping GH Archive chunks with libdeflate (single gzip member, so the size comes from
   the ISIZE trailer).
2. **Parse:** simdjson **On-Demand** for the hybrid layout, and DOM for the generic flatten. `-march=native`
   matters: without it simdjson silently falls back to its scalar kernel.
3. **Build columns:** typed builders (`I64`, `TS_NS`, `BOOL`, `DICT`, `STR`) with validity bitmaps. The large
   text columns stream straight into a zstd context instead of being buffered.
4. **Publish:** write `seg-….bin.tmp`, rename it, delete the chunk, then trim the source to its retention budget,
   oldest segments first.

A thread pool encodes chunks in parallel. In `--watch` mode it polls staging and exits cleanly on SIGTERM.

## Layouts

**GH Archive hybrid.** Fully flattening GH events produced 617 mostly-empty columns, 1.7× *larger* than the
JSON. The hybrid layout keeps the 20 fields that analytics actually use as typed columns, and stores each event's
`payload` as one zstd blob for drill-down. That's **8.8× smaller** than the JSON.

**Generic.** Used for streams and polls: it flattens every path (`commit.record.text`), explodes small numeric
tuples (`coordinates.0/.1/.2`), and infers each column's type per segment. Two rules keep it compact:

* **Sparse spill:** a column present in < 5% of a segment's rows goes into one `_extra` JSON column instead
  of paying 4–8 bytes per row in every row. On Bluesky data that alone shrank segments 6.4×.
* **Text compression:** STR columns with ≥ 4 KiB of text are zstd-compressed, and smaller ones stay raw and zero-copy.

The generic output matches the Python reference encoder byte for byte, down to how floats and escapes are
spelled in `_extra`, and a test enforces it.

## Stream dedupe

Live chunks are deduplicated by a 64-bit hash of each payload's raw bytes, with a 131,072-entry ring per
source. A reconnect replay re-delivers byte-identical events, so this catches every duplicate without
dropping real events. Natural keys can't do that: Bluesky reuses `(did, time_us)` across records of one commit,
and Wikimedia's SSE ids are millisecond timestamps.

## Quality gates

Catch2 tests cover the layouts, dedupe, retention and batch-mode behavior. GitHub Actions builds and tests with
GCC and Clang and runs clang-format and clang-tidy. valgrind reports no leaks on either layout.
