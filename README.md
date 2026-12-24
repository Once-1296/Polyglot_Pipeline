Combining Go, C++, and Python into a single multi-process pipeline is an exceptional architectural exercise. Each language plays to its absolute strengths: Go excels at concurrent network I/O and asynchronous polling; C++ dominates at high-throughput CPU-bound parsing, memory layout optimization, and compression; and Python (Streamlit) provides rapid UI prototyping, data manipulation, and process orchestration.Here is a breakdown of ideal data sources, how to establish the inter-process pipeline, and a structured implementation roadmap.Part 1: Three Great Data Ideas for This PipelineTo test Go's concurrency, C++'s zero-copy compression/key-packing, and Python's visualization, you need datasets that arrive as continuous or periodic JSON streams, feature nested hierarchical keys, and are large enough to benefit from custom binary layouts.GH Archive (GitHub Event Stream)What it is: Hourly JSON-lines streams of every public event on GitHub (pushes, issues, pull requests, stars, forks).Why it fits: The JSON payloads are deeply nested and vary by event type. Go can concurrently fetch hourly archives; C++ can parse, flatten nested keys using variadic templates, and pack them into a compressed columnar binary format; Streamlit can display live developer activity trends, repository leaderboards, and deep-dive search views.Global Flight & Airspace Telemetry (OpenSky Network / Public ADS-B APIs)What it is: Periodic polling endpoints providing live aircraft positions, callsigns, altitudes, velocities, and flight states worldwide.Why it fits: High-frequency, high-volume JSON payloads. C++ can perform lightning-fast spatial indexing and bit-packing, while Python can render interactive flight maps and filtering dashboards in Streamlit via deck.gl or map plugins.Global Seismic & Natural Hazard Grid (USGS Earthquake & NOAA Weather Feeds)What it is: Real-time GeoJSON feeds tracking global earthquakes, volcanic activity, and severe weather warnings updated every minute.Why it fits: Combines timestamped numerical data, geographic coordinates, and rich nested metadata strings. It tests C++ string-pooling and range-query performance, while Python gives you rich geospatial charts and severity filtering.Part 2: How to Combine Them (The Polyglot Pipeline)Bridging Go, C++, and Python without getting bogged down in complex network sockets or IPC overhead is best achieved using a Filesystem-Backed Buffer with Memory-Mapped Views (mmap):[Web APIs] 
    │ (Go: Concurrent HTTP Polling via Goroutines)
    ▼
[Raw JSON Staging / IPC Queue (.jsonl / chunks)]
    │ 
    ▼
[C++ Ingestion & Packing Worker] 
    (Parses JSON, applies variadic key flattening, compresses, writes custom binary file)
    │
    ▼
[Memory-Mapped Binary File (.bin)]
    │
    ▼
[Python Orchestrator & Streamlit UI] 
    (Manages subprocesses, mmaps the binary file for zero-copy read-only views, renders UI)
Key Integration Mechanics:Python as the Supervisor: Python starts the Go binary and C++ binary as background subprocess.Popen processes. It can pass configuration flags or IPC pipe handles, monitor their health, and gracefully terminate them on shutdown.The Data Contract (Go $\rightarrow$ C++): Go writes fetched JSON responses into a staging directory as compressed files or a local message queue (or streams them via stdout/named pipes).The Storage Contract (C++ $\rightarrow$ Python): C++ parses the JSON, flattens hierarchical keys using variadic templates, and serializes records into a contiguous binary format with a fixed-size header and an offset lookup table. Python uses mmap (memory mapping) to read this binary file instantly without deserializing the entire dataset into heap memory.Part 3: Step-by-Step Implementation RoadmapPhase 1: Architectural Definition & Schema DesignTask: Define the core data schema. Decide whether you are storing events as row-oriented structs or column-oriented arrays.C++ Design: Plan how your variadic key packer will work. For example, a template function like pack_nested_keys(buffer, key1, key2, nested_obj...) that hashes or flattens JSON paths (e.g., /actor/id) into fixed-width binary offsets for $O(1)$ lookup.Phase 2: The Go Fetcher WorkerTask: Build a standalone CLI tool in Go.Details: Use net/http with custom transport settings, worker pools (chan channels + goroutines) to poll web APIs concurrently, implement rate-limiting and exponential backoff, and dump raw JSON payloads to disk or pipe them forward.Phase 3: The C++ Ingestion & Compression CoreTask: Build a high-performance C++20 parsing engine.Details: Use a fast JSON library (like simdjson or nlohmann/json). Write multithreaded worker threads (std::jthread / std::async) to ingest raw JSON files, apply your variadic key-packing logic, compress payload blocks (e.g., using Zstandard or LZ4), and output a contiguous binary file format equipped with zero-copy std::string_view wrappers.Phase 4: Python Orchestrator & Streamlit DashboardTask: Build the Python control center (main.py).Details:Use subprocess to spawn and monitor the Go and C++ executables.Build a Streamlit interface with sidebar controls (filters, date/time ranges, search inputs).Load and query the C++ generated binary file using Python's mmap module and numpy / pandas zero-copy buffers for instant filtering and rendering.Phase 5: Integration Testing & BenchmarkingTask: Run the full pipeline end-to-end. Measure ingestion latency in Go, parsing/compression throughput in C++, and UI responsiveness in Python.

---

## Repo layout & quickstart

```
pipeline.toml          single config: sources, disk budget, retention, bench corpus
contracts/FORMAT.md    staging (.jsonl[.gz]) + segment (.bin) formats, encoder CLI contract
fetcher_go/            Go fetcher (stdlib only): worker pool, rate limits, backoff, ETag,
                       disk guard, wire-byte metrics, SSE + hand-rolled WebSocket streams
json_encoder_cpp/      C++ encoder (lilim/Conan): simdjson + libdeflate + zstd; GH hybrid layout,
                       generic flatten identical to pyencoder, stream dedupe, retention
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
git clone --recurse-submodules <superproject-url>     # or: git submodule update --init
git submodule status                                  # which commit each part is pinned at
# after committing inside a part, record its new commit here:
git add json_encoder_cpp && git commit -m "bump json_encoder_cpp"
```

The submodule URLs are `./<dir>` for now, because no remotes exist yet. Once each part has a
remote, point the superproject at it: `git submodule set-url fetcher_go <url>`, and the same
for the other two. A contract change (FORMAT.md) usually touches several parts, so commit
inside each one first, then commit the new pins together with the contract change here.
