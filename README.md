# Polyglot Pipeline

A three-process data pipeline. Each process is written in the language that suits its job:

```
web APIs / streams ──Go fetcher──▶ staging/*.jsonl[.gz] ──C++ encoder──▶ segments/*.bin ──Python──▶ Streamlit
                     concurrent I/O              simdjson, zstd, columnar             mmap, zero-copy
```

* **Go** (`fetcher_go`) fetches GH Archive hours, the Bluesky Jetstream firehose, Wikimedia
  EventStreams and USGS feeds concurrently. It handles rate limits, backoff, resumable cursors and a disk guard.
* **C++** (`json_encoder_cpp`) parses staged chunks with simdjson. It writes immutable columnar
  segments, dedupes stream replays and enforces per-source retention.
* **Python** (`orchestrator_py`) supervises both, reads segments zero-copy via `mmap` + numpy,
  serves the dashboard, and runs benchmarks and soak tests.
* The processes share **files, not sockets**. The contract is [`contracts/FORMAT.md`](contracts/FORMAT.md).

## Results

| | |
|---|---|
| C++ encoder, frozen GH Archive day (15 GB raw JSON, 3.6M events) | **1.17 GB/s** at 4 threads (1.77 GB/s at 8): ~15× the link's ~80 MB/s of raw JSON |
| GH Archive hybrid layout | segments **8.8× smaller** than the raw JSON |
| Live streams (generic layout, sparse spill + zstd text) | segments **0.38×** the raw JSON (they were 3.8×) |
| Python reference encoder | 10.9 MB/s: the baseline the C++ encoder replaces |
| Live freshness, receipt → queryable segment | p95 ≈ 6 s (the 5 s chunk rotation dominates) |
| 2 h live soak | 0 restarts, failures or bad lines. Retention holds caps, and memory is flat once live |

Known limitations for v0.1.0:

* **Linux only:** POSIX `mmap`/signals, and `-march=native` by default.
* **No segment compaction.** Each 5 s stream rotation becomes its own small segment (Wikimedia keeps ~1,700).
* **Bad input is handled differently:** the C++ encoder skips malformed lines, while the Python reference quarantines the whole chunk.
* GH Archive volume dropped 15–40× in late 2025, so heavy benchmarks use the 2025-06-04 corpus.

**Docs: <https://once-1296.github.io/Polyglot_Pipeline/>.** The MkDocs site in `docs/` covers how each part works, how they fit together, results, uses and
improvements. Build it with `make docs` (output in `site/`), or preview it with `uvx --with mkdocs-material mkdocs serve`.
A resume-ready summary is in [RESUME.md](RESUME.md). The project began as [this brainstorm](docs/ORIGINAL_IDEA.md).

## Repo layout & quickstart

```
pipeline.toml          single config: sources, disk budget, retention, bench corpus
contracts/FORMAT.md    staging (.jsonl[.gz]) + segment (.bin) formats, encoder CLI contract
fetcher_go/            Go fetcher (stdlib only): worker pool, rate limits, backoff, ETag,
                       disk guard, wire-byte metrics, SSE + hand-rolled WebSocket streams
json_encoder_cpp/      C++ encoder (lilim/Conan): simdjson + libdeflate + zstd; GH hybrid layout,
                       generic flatten + sparse spill identical to pyencoder, stream dedupe, retention
orchestrator_py/       supervisor, mmap segment reader, Python reference encoder, Streamlit app
```

Sources: **GH Archive** (bulk, benchmark corpus = 2025-06-04), **Bluesky Jetstream** +
**Wikimedia EventStreams** (true live), **USGS** (small edge cases).

Machine limits this is tuned for: ~10.8 MB/s network, 20 GB data budget (fetching pauses
above it or below 10 GB free disk). The dashboard shows both live.

```sh
make build          # go build + uv sync + C++ (cmake release; first run builds Conan deps)
make test           # go vet/test + ctest (Catch2) + pytest (incl. C++↔Python compat)
make run            # fetcher + encoder + dashboard on http://localhost:8501
make bench          # C++ encoder on the frozen 1-day corpus (fetched once, ~1.9 GB)
make bench-compare  # python vs cpp-generic vs cpp on 2 corpus hours
uv run --project orchestrator_py polyglot bench --reuse-corpus --impl cpp --threads 8 --keep-segments
uv run --project orchestrator_py polyglot soak --duration 2h   # with `make run` going: RSS/CPU,
uv run --project orchestrator_py polyglot soak-report          # freshness, backlog, dedupe, verdicts
```

The dashboard's **GH Archive analytics** tab (events over time, hourly type mix, top
types and repos, merge rate) runs numpy over the zero-copy hybrid columns. It reads
live segments, or the frozen corpus day once `bench --keep-segments` has kept it
(3.6M events aggregate in ~3 s).

## Repositories

This is a superproject. Each part is its own git repo, pinned here as a submodule:

| path | repo | contents |
|---|---|---|
| `fetcher_go/` | Go fetcher | fetch + stage |
| `json_encoder_cpp/` | C++ encoder (lilim/Conan) | stage → segments |
| `orchestrator_py/` | Python orchestrator | supervise, read, dashboard |

The superproject itself owns the cross-cutting pieces: `pipeline.toml`, `contracts/FORMAT.md`, `Makefile`.

```sh
git clone --recurse-submodules https://github.com/Once-1296/Polyglot_Pipeline.git
git submodule status                                  # which commit each part is pinned at
# after committing inside a part, record its new commit here:
git add json_encoder_cpp && git commit -m "bump json_encoder_cpp"
```

The submodules point at the public GitHub repos `Once-1296/{fetcher_go,json_encoder_cpp,orchestrator_py}`.
A contract change (FORMAT.md) usually touches several parts, so commit
inside each one first, then commit the new pins together with the contract change here.

## License

All four repos (the superproject, `fetcher_go`, `json_encoder_cpp`, `orchestrator_py`) are
MIT-licensed. Third-party C++ dependencies: simdjson (Apache-2.0),
zstd (BSD), libdeflate (MIT), Catch2 (BSL-1.0, tests only).
