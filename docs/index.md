# Polyglot Pipeline

A three-process data pipeline. Each process is written in the language that suits its job, and they're
connected by files on disk, not sockets.

```mermaid
flowchart LR
    W[("Web APIs &amp; streams<br/>GH Archive · Jetstream<br/>Wikimedia · USGS")] --> G
    G["<b>Go fetcher</b><br/>concurrent I/O, cursors,<br/>rate limits, disk guard"] -- "staging/*.jsonl[.gz]" --> C
    C["<b>C++ encoder</b><br/>simdjson, columnar,<br/>zstd, dedupe, retention"] -- "segments/*.bin" --> P
    P["<b>Python</b><br/>supervisor · mmap reader<br/>Streamlit dashboard"]
    P -. "starts, restarts, monitors" .-> G
    P -. "starts, restarts, monitors" .-> C
```

| Part | Language | Job |
|---|---|---|
| [`fetcher_go`](fetcher.md) | Go (stdlib only) | Pulls hourly archives, polls APIs and holds WebSocket/SSE streams. Stages raw JSON chunks. |
| [`json_encoder_cpp`](encoder.md) | C++20 | Parses chunks with simdjson. Writes immutable columnar segments, dedupes replays, enforces retention. |
| [`orchestrator_py`](orchestrator.md) | Python | Supervises both, reads segments zero-copy via `mmap`, serves the dashboard, runs benchmarks and soaks. |

![The live dashboard: disk, network, backlog, and per-source rates](img/dashboard-pipeline.png)

## Headline numbers

* **1.17 GB/s** of raw JSON through the C++ encoder (4 threads; 1.77 GB/s at 8). That's ~15× what the
  network can deliver.
* **8.8× smaller** than the JSON for GH Archive (hybrid layout), and **0.36×** the JSON for live streams.
* **~6 s** from an event arriving to it being queryable (p95), dominated by the 5 s chunk rotation.
* **6 h + 2 h live soaks:** 0 restarts, 0 failures, 0 bad lines, and valgrind-clean.

Details are on [Results](results.md).

## Quickstart

```sh
git clone --recurse-submodules https://github.com/Once-1296/Polyglot_Pipeline.git
cd Polyglot_Pipeline
make build      # go build, uv sync, C++ release build (the first run builds Conan deps)
make test       # Go, Catch2 and pytest, including the C++↔Python compatibility test
make run        # fetcher + encoder + dashboard on http://localhost:8501
```

You need Go 1.25+, Python 3.12+ with [uv](https://docs.astral.sh/uv/), a C++20 compiler, CMake + Ninja and
Conan 2. The pipeline is Linux only.

To build these docs: `make docs`, or `uvx --with mkdocs-material mkdocs serve`.
