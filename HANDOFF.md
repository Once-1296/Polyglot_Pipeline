# Handoff: Polyglot Pipeline

Written 2026-12-24 at the end of the first working session. This file is for the next agent
(new chat, no shared context). The README covers the original idea. **This file covers
what exists, what was decided, what was measured, and what's next.**

## 1. What this is

A three-process data pipeline. Each process is in the language that suits its job:

```
web APIs/streams ──Go fetcher──▶ data/staging/*.jsonl[.gz] ──C++ encoder──▶ data/segments/*.bin ──Python──▶ Streamlit
                    (fetcher_go)                            (json_encoder_cpp)                 (orchestrator_py)
```

- **Go** fetches concurrently and writes raw JSON "chunks" (written to `.tmp`, then renamed).
- **C++** parses the chunks (simdjson), writes immutable columnar "segments", and dedupes streams.
- **Python** supervises all processes, reads segments zero-copy via mmap, serves the dashboard, and runs benchmarks and soaks.
- **The contract between them is `contracts/FORMAT.md`. Read it first.** It defines the
  byte layouts, the encoder CLI, the dedupe rules and the GH Archive "hybrid" column layout.

## 2. Repos (git submodules)

The user wanted each part as its own repo. `Polyglot_Pipeline/` is the superproject.

| path | branch | head | notes |
|---|---|---|---|
| `.` (superproject) | main | (this commit) | `pipeline.toml`, `contracts/`, `Makefile`, `README.md`, this file |
| `fetcher_go/` | main | 66381d8 | Jetstream `max_replay` + backoff fix, release prep |
| `json_encoder_cpp/` | main | 2a96759 | the user's pre-existing lilim repo. `feat/encoder` was fast-forward merged into `main` on 2026-12-25 (the branch was deleted after the merge). 81f957d = sparse spill, 9b1abf8 = clang-format pass, 5200851 = STR zstd, 184dd23 = GitHub CI |
| `orchestrator_py/` | main | 583ddc9 | phase-aware soak report, spill reader, LRU blob cache, dashboard rows/s, DICT null fix, release prep |

Session 3's work (§6a) is committed but **not deployed**: soak 3 is still running the old binaries.

- **Remotes: public GitHub repos** (created private 2026-12-25, made public by the user 2026-12-26) `Once-1296/Polyglot_Pipeline` (superproject) and
  `Once-1296/{fetcher_go,json_encoder_cpp,orchestrator_py}`. `.gitmodules` points at them over HTTPS. `gh` is authenticated.
  Clone with `git clone --recurse-submodules https://github.com/Once-1296/Polyglot_Pipeline.git`.
- Submodule `.git` dirs are **not** absorbed (each keeps its own `.git`), on purpose.
- Workflow: commit inside the part, then `git add <part>` and commit in the superproject.
- Commits so far used these trailers: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`
  and a `Claude-Session:` link. Use whatever attribution your session's instructions give.

## 3. Build / test / run

Toolchain: Go 1.27, Python 3.12 + uv, g++ 16 / clang, CMake + Ninja, Conan 2.34, lilim.

```sh
make build          # go build, uv sync, and cmake release for C++ (first C++ configure builds Conan deps, ~2 min)
make test           # go vet/test + ctest (Catch2) + pytest (16 tests, incl. a C++↔Python compat test)
make run            # supervisor: fetcher + C++ encoder + dashboard at http://localhost:8501
make bench          # C++ on the frozen corpus (reuses data/bench/corpus if present)
make bench-compare  # python vs cpp-generic vs cpp on 2 corpus hours
uv run --project orchestrator_py polyglot soak --duration 2h   # while `make run` is running
uv run --project orchestrator_py polyglot soak-report [file]
```

- The C++ side is managed by **lilim**. Add dependencies with `lilim add dep …`, or edit
  `lilim.toml` and run `lilim sync`. Don't hand-edit lilim-managed files (`cmake/*`,
  `conanfile.py`, `CMakePresets.json`). `CMakeLists.txt`, `src/`, `apps/` and `tests/test_main.cpp` are ours.
- The CLI binary is at `json_encoder_cpp/build/release/json_encoder_cli`.

## 4. Decisions the user made (don't relitigate)

- **Sources:**
  - GH Archive is the main source and benchmark. The **frozen corpus is the full day 2025-06-04**.
  - Bluesky Jetstream and Wikimedia EventStreams are the "true live" sources.
  - USGS earthquakes is the small edge-case source.
- **Disk budget: 20 GB** for everything under `data/`. The fetcher pauses when the budget is exceeded or when **< 10 GB is free**.
- **GH Archive layout in C++: hybrid.** That means 20 typed columns plus the raw `payload` as one zstd STR column (see FORMAT.md).
- **Go WebSocket client: hand-rolled** (`fetcher_go/internal/ws`). Go stays stdlib-only, so no deps.
- **Three separate repos as submodules.**
- The user asked to **always keep an eye on disk space and network speed.**

## 5. Machine limits (measured)

- Disk: ~74 GB free on `/` (198 GB total). **`/tmp` is a 15 GB tmpfs (RAM): never put bulk data there.**
- Network: **~10.8–12 MB/s total, link-bound.** Parallel downloads don't help.
- Hardware: 16 cores, 31 GB RAM (~19 GB available). AVX2, no AVX-512.
- **GH Archive volume dropped 15–40× from late 2025.** 2025-06 hours are ~78 MB gzip (550 MB raw, ~190k events). Hours in Dec 2026 are ~5 MB. Live GH Archive is therefore light, and heavy benchmarks must use the 2025 corpus.
- Live stream rates: Jetstream ~440–600 events/s (~230 KB/s); Wikimedia ~30–45 events/s.

## 6. Results so far

**Encoders on the corpus.** The corpus is 24 chunks: 2.38 GB on disk, 15.04 GB raw, 3.6M events.

| impl | throughput (raw JSON) | segments vs raw | peak RSS |
|---|---|---|---|
| Python (2 h) | 10.9 MB/s | 1.7× larger | — |
| C++ generic (2 h) | 206 MB/s | 1.7× larger (identical to Python) | 4.1 GB |
| **C++ hybrid, 4 threads (full day)** | **1.17 GB/s** (12.9 s) | **8.8× smaller** (1.72 GB) | 3.4 GB |
| C++ hybrid, 8 threads | 1.77 GB/s (8.5 s) | 8.8× smaller | 6.5 GB |

The network delivers ~80 MB/s of raw JSON, so the encoder is ~15× faster than needed.

**Soak.** It was planned for 2 h but **stopped at 34 min** (the user had to shut down). Samples are in
`data/run/soak-1798131025.jsonl`, and the report is `soak-1798131025.report.json`.

- **Freshness** (time from receipt to a published segment), p50 / p95 / max:
  - Jetstream: 4.3 / 5.3 / 5.3 s
  - Wikimedia: 4.2 / 6.0 / 7.4 s

  That's essentially the 5 s chunk rotation.
- **Backlog** was 0 the whole time. 0 failures, 0 bad lines, 0 dups, 0 restarts. Wikimedia reconnected twice and resumed fine.
- **Encoder: 714 chunks, 1.06M rows.** Chunk times p50 / p95 / max were 34 / 133 / 240 ms. Total CPU was 9.5 s over 34 min (~0.5%).
- **Encoder RSS plateaued.** It went 98 → 333 MB in the first ~9 min, then only +9 MB over the next 23 min.
  The report's "possible leak (175 MB/h)" verdict is **an artifact**: the slope is dominated by
  warm-up, because only the first 10% of samples are skipped.
- Fetcher stayed at ~23–30 MB, UI at ~66 MB.
- **Not covered:** retention never triggered live. Jetstream segments reached 1.5 GB of their 2 GB cap.
  A long soak is still needed for retention, overnight RSS, and the GH Archive hourly roll-over.

**Soak 2 (2026-12-25, full 2 h, 10:47–12:47 IST).** Samples are in `data/run/soak-1798175824.jsonl`
(report `.report.json`). The run had two phases, because Jetstream resumed from yesterday's saved cursor **11.7 h behind**:

- **Catch-up (10:47–12:02).** Jetstream replayed at ~18k ev/s, saturating the ~12 MB/s link. The server dropped the
  connection about once a minute (49 reconnects, EOF or reset), and redelivered events were deduped correctly (99k dups).
  The encoder kept up (backlog ≤ 1, chunk p95 219 ms). Its RSS rose to ~500 MB because of the 8 MB size-capped chunks.
- **Live (12:02–12:46).** Lag ≤ 51 s, 1 reconnect. Jetstream freshness p50 / p95 / max 3.5 / 6.2 / 6.4 s, Wikimedia p95 6.1 s.
  Encoder RSS stayed flat between 450 and 507 MB, ending at 456 (slope slightly negative). **No leak.**
- **Retention works live:** Jetstream held at 2.0 GB and Wikimedia at ~0.5 GB. GH Archive hourly roll-over worked
  (hours 3, 4, 5 and 6 each arrived at about :15 past the hour).
- 0 restarts, 0 failures, 0 bad lines. `data/` stayed at 6.3 GB and free disk never dropped below 72 GB.
- The report's two verdicts ("encoder possible leak 100 MB/h", "Jetstream p95 freshness 61 s") are **both catch-up
  artifacts**. The report doesn't split by phase yet.
- Live row rate was only ~323 rows/s across all sources, below the ~470–640 expected. That's possibly holiday traffic.

**Follow-ups from soak 2:**
- Freshness is measured from `_fetched_at` (receipt), so it can't see upstream staleness: during catch-up it read
  4–60 s while the data was hours old. Report upstream lag next to freshness, or exclude samples where lag > N s.
- Consider capping how far back the Jetstream cursor may resume (or rate-limiting the replay), and backing off less
  aggressively than 1 min when the server drops us during a replay.
- The soak warm-up skip is now a fixed 15 min (`WARMUP_S` in `soak.py`, committed efd272b). On soak 1 it turns the
  false 175 MB/h leak into 33.9 MB/h.

## 6a. Session 3 (2026-12-25 afternoon): soak 3 + fixes

**Soak 3 result: PASS** (5.99 h, 720 samples, old binaries). Encoder live-phase RSS slope **+1.8 MB/h**: it sat at
712–736 MB after the catch-up, with one 19 MB step at 16:48. **No leak.** Fetcher stayed at 23–32 MB and the UI at 66 MB.
There were 0 restarts, 0 failures and 0 bad lines; the backlog maxed at 1, and free disk never dropped below 69 GB.
Freshness p50/p95: Jetstream 3.0/6.1 s, Wikimedia 2.6/6.2 s. Catch-up episodes:
start-up (Jetstream 1.3 h behind, ~3 min, 4 reconnects) and a **~2 min local network outage at 19:15**
(`no data for 1m0s`, then DNS i/o timeouts). That outage is the 104–134 s freshness max. Both streams self-recovered.
Wikimedia's server resets the stream every ~15 min (`CANCEL received from peer`), and it reconnects in 1 s.
The report now splits catch-up into **episodes**. It used to read "229 min" by spanning first to last sample.

**Deployed 21:30.** `make build && make test` was green (compat test against the release encoder). A **2 h validation soak** is
running 21:30 → ~23:30 in `data/run/soak-1798214444.jsonl`, with `systemd-inhibit` until ~23:45. The new fetcher loaded
`max_replay`.

**Soak 3 (6 h) is running:** 15:28 → ~21:28 IST, samples in `data/run/soak-1798192706.jsonl`. It runs on the
**old** binaries (the fixes below aren't deployed yet). The pipeline, soak and `systemd-inhibit` (until ~21:43) were all
started with `setsid nohup`, so they survive the Claude session. At its end, run
`polyglot soak-report data/run/soak-1798192706.jsonl` with the *new* report code (the recorder prints the old one).
It started 2.7 h behind: Jetstream caught up within ~18 min (4 reconnects). Encoder RSS was 713 MB at 18 min, so
check the live-phase slope.

Fixes made while it ran, all tested (go test, Catch2, pytest 19/19 incl. compat against the new C++ build):

1. **Fetcher, Jetstream `max_replay`** (`pipeline.toml`: `max_replay = "1h"`). A stale cursor is clamped to
   now − 1 h, with a `replay capped` warning that logs the skipped duration. Reasoning: the 2 GB retention held ~1.3 h,
   so older replay was deleted on arrival. (With the spill below, 2 GB now holds much longer: revisit the 1 h.)
   Verified live with a 3 h-old cursor and `max_replay = "2m"`.
2. **Fetcher backoff:** a session that delivered events for ≥ 5 s now resets the backoff (`healthySession`).
   Previously only > 1 min did, so replay sessions that the server dropped every ~40–70 s escalated to a 1 min wait.
3. **Soak report is phase-aware:** a sample with a stream > 120 s behind upstream counts as catch-up. It's excluded
   from freshness stats and verdicts, and RSS slopes start after both the warm-up and the catch-up. Notes report the
   duration, max lag and reconnects. Soak 2 now reads PASS (encoder live slope −102 MB/h, Jetstream p95 6.25 s).
   **Wikimedia replays too** (SSE `Last-Event-ID`): 7.4 h behind for 2 min in soak 2.
4. **Dashboard:** the sources table shows `rows/s (1 min)` from published segments (`created_ns` + `row_count`)
   next to the lumpy fetcher `records_per_s` (gotcha 10). The helper lives in `app.py`, so the running UI never
   mixes old and new `polyglot` modules (gotcha 7).
5. **Reader bug: all-null DICT columns crashed `to_pandas`.** C++ writes code 0 under nulls even with an *empty*
   pool (live GH `payload.ref`/`ref_type` are all-null in Dec 2026). `pd.Categorical.from_codes` range-checked it.
   Nulls are now mapped to −1 first. Found by rendering the dashboard headlessly with `streamlit.testing.AppTest`.
6. **Generic sparse spill into `_extra`** (FORMAT.md "Generic layout: sparse spill"). The user picked this over a
   Jetstream-specific hybrid. Columns in < 5% of a segment's rows are folded into one zstd JSON column, byte-identical
   between C++ and Python. On a live sample, Jetstream segments are **6.4× smaller** and the total went from
   3.8× to **0.64× the raw JSON**, at the same speed. `Segment.to_pandas(columns=[…])` rebuilds spilled columns.
   All-null columns are no longer stored.

7. **zstd for generic STR columns with ≥ 4 KiB of text** (C++ `kZstdMinBytes`), plus a byte-bounded LRU for
   decompressed blobs in the reader (`binfile.BLOB_CACHE`, 256 MiB). The old per-segment cache kept every blob
   forever, which a long-lived dashboard would have grown without bound. Live sample: Jetstream 4.8× and Wikimedia
   2.25× smaller than before, total **0.38×** the raw JSON, and a full read is 4.6× faster.

**Release decisions (user, 2026-12-25):** GitHub repos (private at first, **public since 2026-12-26**). **MIT** license. Segment compaction is a
**known limitation**. Text compression went in (item 7). `json_encoder_cpp` was **relicensed Apache-2.0 → MIT** (user's call).
The user approved **creating the private GitHub repos and pushing once the validation soak (checklist step 2) passes**.
`gh` is authenticated as Once-1296.

**Release prep done:** MIT LICENSE files (superproject, fetcher, orchestrator), READMEs for both, a new superproject
README (the original brainstorm moved verbatim to `docs/ORIGINAL_IDEA.md`), and `CHANGELOG.md` (v0.1.0, unreleased).
Version 0.1.0 is aligned across the repos. GitHub Actions: Go (gofmt/vet/test -race/build) and Python (uv + pytest).
C++ via `lilim add ci github`, with `windows-msvc` dropped (POSIX code) and a clang-format pass so the format gate passes.

**To deploy:** stop the pipeline (SIGINT the supervisor PID from `status.json`), then `make build && make test`
(this rebuilds the release encoder and fetcher), then `make run`. The C++ was tested from `json_encoder_cpp/build/spill`
(a separate build dir, so the running binary wasn't replaced). Delete it after deploying. Run the compat test against a
non-release binary with `POLYGLOT_CPP_CLI=<path> uv run pytest`.

## 7. Things that bit us (gotchas)

1. **simdjson On-Demand picks its SIMD kernel at *compile* time.** Without `-march` it is the
   scalar "fallback". `JSON_ENCODER_CPP_NATIVE` (default ON) adds `-march=native`, which gives the haswell kernel.
   `simdjson::builtin_implementation()` lies here, because it's compiled inside the prebuilt
   lib. Check the `SIMDJSON_BUILTIN_IMPLEMENTATION` macro in *our* compilation unit instead.
2. **Stream dedupe must use a hash of the raw payload bytes.**
   - `(did, time_us)` is not unique: one Jetstream commit emits post + threadgate + postgate (~2% of events).
   - Wikimedia SSE ids are ms timestamps that repeat.

   Natural keys silently dropped real events; this is fixed and tested.
3. **Memory:** the GH `payload` column must stream into zstd (`ZstdStream`). Buffering it, plus
   `ZSTD_compressBound` with no shrink, cost ~1 GB per thread.
4. **Range-for over `get_object().value_unsafe()`** dangles in C++20. Copy the `dom::object` handle first.
5. **Vega-Lite shows times in the browser's local zone** (the user is in IST). Charts use `scale=alt.Scale(type="utc")`.
6. **The Streamlit dark background is `#171614`** (sampled), not `#0e1117`. The dataviz palette
   was validated against `#ffffff` / `#171614`.
7. **Streamlit doesn't reload imported modules.** After editing `polyglot/*.py`, restart the server.
8. **`pkill -f <pattern>` matched our own shell** and killed it. Kill by port (`fuser -k 8502/tcp`) or by exact PID.
9. **The supervisor's `cpu_pct` uses a 2 s window,** so a low-duty encoder reads 0%. The soak recorder now
   stores cumulative `cpu_s` and the report diffs it. The 2026-12-24 soak predates this, so its encoder CPU column reads ~0.
10. **Fetcher `records_per_s` for streams is lumpy.** Records are counted at chunk commit
    (every 5 s) and rates over 5 s windows, so p50 can read 0. Use encoder rows for stream throughput.
11. **Bad input is handled differently:** Python quarantines a whole chunk on one bad line, while C++
    skips bad lines (`bad_lines`). This is documented in FORMAT.md.
12. **Background tasks die with the Claude session.** Soak 2's `systemd-inhibit` was killed when the CLI exited.
    Use `setsid nohup … &` for anything that must outlive the session.
13. **Don't replace binaries or restart processes mid-soak.** Build into a separate dir, and keep new dashboard code
    out of `polyglot/*` modules that the running UI has already imported.
14. **Both streams resume from a saved cursor,** so the first minutes after any downtime are a replay at link speed.
    Freshness (measured from receipt) can't see that: check `upstream_lag_s`.
15. **lilim rewrites the deleted scaffold `src/json_encoder_cpp.cpp`** (the hello-world `greet`) every time it
    regenerates files (`add`, `remove`, `sync`). It isn't compiled (CMakeLists lists sources explicitly). Delete it
    before committing.
16. **Never materialize a whole window in the dashboard.** Its default window is "all". 2 GB of Jetstream
    segments as pandas reached 27 GB and was OOM-killed (fixed: `PREVIEW_ROWS` in `app.py`). Run
    headless UI checks under `systemd-run --user --scope -p MemoryMax=4G` so a mistake can't take down the soak.

## 8. Data on disk (`data/`, ignored by git)

- `bench/corpus/gharchive/`: the frozen 2025-06-04 corpus (2.3 GB). **Keep it:** re-downloading costs ~3 min and 1.9 GB.
- `bench/segments/`: the hybrid C++ output for that day (1.6 GB), kept for the dashboard's
  "Frozen corpus" mode in the GH Archive analytics tab. Safe to delete.
- `bench/report-*.json`: benchmark reports.
- `segments/`, `staging/`, `run/`: live pipeline state. `run/` holds the logs, `status.json` and the soak files.
- Total ~5.4 GB of the 20 GB budget.

## 9. Release checklist (v0.1.0) and next steps

1. ~~Soak 3 report~~: PASS (above).
2. ~~Deploy~~ (done 21:30), then a ≥ 2 h validation soak (running) on the new binaries. Check segment sizes, mixed old/new segments,
   UI RSS (LRU cache), and `max_replay` after a restart. Recalibrate the retention caps: 2 GB of Jetstream now holds ~8 h or more.
**Validation soak: PASS** (21:30–23:30, new binaries): output 0.36× raw, freshness p95 5.6/6.2 s, 0 restarts.
The encoder's RSS slope was 48.9 MB/h (just under the 50 threshold), so it was investigated. **No leak:** valgrind showed 0 bytes
in use at exit for both the generic (live sample) and GH hybrid (20k-event corpus slice) paths, and a watch-mode
repeat workload (150 rounds, 3,450 chunks, retention on) held RSS flat at 52–66 MB. The live steps coincide with GH
Archive's hourly batch at :15 (glibc high-water mark). Optional fix: `malloc_trim(0)` after a GH chunk.
**Released 2026-12-25 ~23:50:** repos created and pushed, CI green, fresh clone `make build && make test` green,
`feat/encoder` deleted, `v0.1.0` tagged in all four. Gotcha: CI's clang-format (Ubuntu 24.04) and the local one (23)
disagree on `T x{};`. Write `T x = {};` (the only such spot was the CLI's `sigaction`).

3. ~~Create the 4 **private** GitHub repos~~ (done) (approved, `gh` already authenticated). Then `git remote add`, `git submodule set-url`
   ×3, push all, and watch CI go green. Then do a fresh-clone test: `git clone --recurse-submodules` + `make build && make test`.
4. ~~Delete `feat/encoder`, tag `v0.1.0`, date the CHANGELOG~~ (done)

### Earlier suggestions

1. **Run a full soak** (≥ 2 h, ideally overnight): `make run`, then `polyglot soak --duration 8h`.
   Confirm that retention triggers (Jetstream hits 2 GB in ~1.3 h), that RSS stays flat, and that GH
   Archive's hourly roll-over works. Also fix the soak report's slope:
   skip a fixed warm-up (e.g. 15 min), not 10% of the samples.
2. **Create remotes** (lilim set up GitLab CI for the C++ repo), set the submodule URLs, and
   decide whether `json_encoder_cpp` should merge `feat/encoder` into `main`.
3. ~~Dashboard rows/s~~ and ~~stream segment size~~: done in session 3 (§6a), deploy pending.
4. **Optional encoder work:**
   - Zstd for wide dense generic STR columns (Wikimedia is dense text: the spill saves only ~5% there).
   - Segment compaction: Wikimedia has ~1,700 segments of ~200–400 rows (5 s rotation). The reader has to merge
     the column unions and handle differing dtypes. Alternatively, rotate streams less often, at a freshness cost.
   - Revisit Jetstream `max_replay` and the retention caps now that segments are ~6× smaller.
5. **Upload:** possibly a Streamlit "upload/explore a corpus day" flow, or more GH queries
   (time-to-merge would need more hot fields in the hybrid layout).

**Docs site:** <https://once-1296.github.io/Polyglot_Pipeline/>, deployed by `.github/workflows/docs.yml` (GitHub Pages,
build type "workflow") on every push to `docs/**` or `mkdocs.yml`. Build it locally with `make docs`. The screenshots in `docs/img/`
were taken from the live dashboard with Playwright and the system Chromium (`uv run --with playwright`).

## 10. Memory

There are persistent notes for future sessions in
the Claude Code project-memory folder for this repo (`~/.claude/projects/<repo-path>/memory/`)
(index: `MEMORY.md`): pipeline decisions, machine limits, the soak, and the repo layout.
`soak-2026-12-24.md` there is now superseded by §6 above.
