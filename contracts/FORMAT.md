# Pipeline Data Contracts

Two file-based contracts connect the three processes. Each one has a single
writer and a single reader, and every file is published by **write-to-`.tmp`
then `rename(2)`**. A reader never sees a half-written file, and nothing in
place is ever rewritten.

```
Go fetcher ──(1) staging/*.jsonl──▶ C++ encoder ──(2) segments/*.bin──▶ Python / Streamlit
```

---

## 1. Staging chunks (Go → C++)

**Location:** `<staging>/<source>/<fetched_at_ns>-<key>.jsonl[.gz]`

* Request/response sources (`poll`, `gharchive`) write **one file per fetch job**: one
  poll response, or one archive hour. Stream sources (`sse`, `jetstream`) write
  **rotated files** with the key `live`, committed every `rotate_every` (default 5s)
  or `rotate_bytes` (default 8 MiB), whichever comes first.
* `gharchive` chunks are **gzip** (`.jsonl.gz`, level 1, a single gzip member, so
  the ISIZE trailer gives the uncompressed size). That makes them ~7× smaller on disk.
  All other chunks are plain `.jsonl`. The C++ side must read both.
* Go writes `*.tmp` and renames it on success. C++ must **ignore `*.tmp`**.
* Process files in lexical order: the zero-padded `fetched_at_ns` prefix makes that chronological.
* After C++ has durably encoded a chunk, it **deletes** the chunk. A chunk that
  fails to parse is renamed to `*.bad` and skipped.
* Dot-entries belong to Go and C++ must not touch them:
  `<source>/.done/<key>` (archive resume) and `<source>/.cursor` (stream resume position).

**Each line is one envelope (UTF-8 JSON, no inner newlines):**

```json
{"src":"jetstream","key":"1766600000123456","fetched_at_ns":1766600000123456789,"payload":{...}}
```

| field           | type   | meaning                                                                                  |
|-----------------|--------|------------------------------------------------------------------------------------------|
| `src`           | string | source name from config                                                                  |
| `key`           | string | poll: unix seconds · archive: `YYYY-MM-DD-H` · jetstream: event `time_us` · sse: `Last-Event-ID` |
| `fetched_at_ns` | int64  | wall clock when the response (poll/archive) or the event (streams) was received          |
| `payload`       | any    | the raw upstream JSON, compacted but otherwise untouched                                 |

Poll sources produce **one envelope per response**, so the payload is the whole
document (for example a GeoJSON FeatureCollection) and must be exploded into rows.
Archive and stream sources produce **one envelope per event**.

**Delivery is at-least-once.** Jetstream reconnects rewind 5 s, and SSE resumes from
the last committed ID. The encoder dedupes **stream chunks** (`*-live.jsonl`) by
**hash of the raw payload bytes**: a reconnect replay is a byte-identical re-delivery.
Natural keys are *not* unique, and using them silently drops real events (measured):
one Jetstream commit emits several records sharing `(did, time_us)` (~2% of events),
and Wikimedia SSE IDs are millisecond timestamps shared by concurrent events.
USGS polls overlap by design. Those are *revisions*, deduped by the reader on feature
`id` (keep the newest `properties.updated`). GH Archive hours are idempotent via `.done`.

### Encoder CLI contract

`polyglot.pyencoder` and `json_encoder_cli` (C++) take the same flags, so they can be swapped freely in benchmarks:

```
encoder --staging DIR --segments DIR [--watch] [--retention-gb GB] [--retention SRC=GB]...
        [--threads N] [--batch-rows N] [--zstd-level N] [--profile auto|generic]
```

* Without `--watch`: consume every published chunk, then exit 0 (2 if any chunk failed).
* With `--watch`: keep polling and exit cleanly on SIGTERM/SIGINT. Chunks not yet
  started stay in staging.
* After each chunk, delete that source's **oldest** segments until the source fits its budget.
* `--profile auto` (C++ default) picks the GH Archive hybrid layout when a chunk's first
  payload looks like a GH event. `generic` forces the generic flatten (with sparse spill),
  the same output as Python.
* Bad input: C++ skips malformed lines and counts them in `bad_lines`. A chunk with no
  good lines, or one that can't be decoded, is renamed `*.bad`. (Python quarantines
  the whole chunk on any bad line.)
* Log JSON lines to stderr. The final line carries `"metrics": true` with `chunks`, `rows`,
  `in_bytes`, `elapsed_s` (C++ adds `raw_bytes`, `out_bytes`, `bad_lines`, `dup_rows`, `failed`).

---

## 2. Segment files (C++ → Python)

**Location:** `<segments>/<source>/seg-<first_ts_ns>-<seq>.bin`

* Columnar, **immutable**, little-endian. Every section starts on an
  8-byte boundary so `numpy.frombuffer` can view it zero-copy.
* C++ writes `seg-*.bin.tmp` and renames it. A file is never modified after the rename,
  so a reader's `mmap` can't hit `SIGBUS` from truncation. Compaction writes a *new*
  merged segment and only then unlinks the inputs.
* Python's reference writer (`orchestrator_py/polyglot/binfile.py::write_segment`)
  is the executable spec. C++ output should round-trip through `Segment`.

### Layout

```
offset 0        FileHeader                (64 bytes)
offset 64       ColumnDesc[col_count]     (96 bytes each)
...             column sections (data / aux / validity), each 8-byte aligned
```

### FileHeader (64 bytes)

| off | size | type     | field         | notes                                 |
|----:|-----:|----------|---------------|---------------------------------------|
|   0 |    8 | char[8]  | `magic`       | `"PGSEG\0\0\1"`                       |
|   8 |    2 | u16      | `version`     | `1`                                   |
|  10 |    2 | u16      | `flags`       | reserved, 0                           |
|  12 |    4 | u32      | `col_count`   |                                       |
|  16 |    8 | u64      | `row_count`   |                                       |
|  24 |    8 | i64      | `min_ts_ns`   | min of the time column, for pruning   |
|  32 |    8 | i64      | `max_ts_ns`   | max of the time column                |
|  40 |    8 | i64      | `created_ns`  |                                       |
|  48 |   16 | u8[16]   | reserved      | zero                                  |

### ColumnDesc (96 bytes)

| off | size | type     | field       | notes                                              |
|----:|-----:|----------|-------------|----------------------------------------------------|
|   0 |   40 | char[40] | `name`      | flattened JSON path, `.`-joined, NUL-padded        |
|  40 |    1 | u8       | `dtype`     | see table below                                    |
|  41 |    1 | u8       | `encoding`  | 0 = raw, 1 = zstd (STR only, see below), 2 = lz4 (reserved) |
|  42 |    2 | u16      | reserved    |                                                    |
|  44 |    4 | u32      | reserved    |                                                    |
|  48 |    8 | u64      | `data_off`  |                                                    |
|  56 |    8 | u64      | `data_len`  | bytes on disk                                      |
|  64 |    8 | u64      | `aux_off`   | STR / DICT only, else 0                            |
|  72 |    8 | u64      | `aux_len`   |                                                    |
|  80 |    8 | u64      | `valid_off` | validity bitmap, LSB-first, 1 = present; 0 = none  |
|  88 |    8 | u64      | `valid_len` |                                                    |

### dtypes

| id | name   | data section                         | aux section                                  |
|---:|--------|--------------------------------------|----------------------------------------------|
|  1 | I64    | `i64[row_count]`                     | –                                            |
|  2 | F64    | `f64[row_count]`                     | –                                            |
|  3 | I32    | `i32[row_count]`                     | –                                            |
|  4 | F32    | `f32[row_count]`                     | –                                            |
|  5 | BOOL   | `u8[row_count]` (0/1)                | –                                            |
|  6 | TS_NS  | `i64[row_count]` unix nanoseconds    | –                                            |
|  7 | STR    | `u32 offsets[row_count + 1]`         | UTF-8 bytes; row *i* = `aux[off[i]:off[i+1]]` |
|  8 | DICT   | `u32 codes[row_count]`               | `u32 n; u32 offsets[n+1]; bytes` (string pool) |

Use DICT (string pooling) for low-cardinality strings such as event type, repo
name, or callsign. Use STR for free text.

**`encoding = zstd`** is defined for STR only. The **aux** section (the byte blob) is one
zstd frame, while `data` (u32 offsets into the *decompressed* blob) and validity stay raw,
so lengths and nulls remain zero-copy. Readers decompress the blob once per segment.

### Column names

Flattened JSON paths joined with `.`. Numeric lists of ≤ 4 items are exploded to
`.0`, `.1`, …, and other lists are stored as JSON text. Names longer than 40 bytes are cut to
≤ 31 bytes on a UTF-8 boundary, then `~` + 8 lowercase hex of **FNV-1a-32** of the full path.

### Standard columns

Every encoder emits `_src` (DICT), `_key` (the envelope key) and `_fetched_at`
(TS_NS, which is the header's time column).

### Generic layout: sparse spill into `_extra`

Full flattening stores every column at full width, so a field that appears in a few rows
still costs 4–8 bytes per row in every row. Jetstream segments held ~150 columns, 127 of them
in < 5% of rows, and came out **3.8–4.5× larger than the raw JSON**. Both encoders therefore
apply this rule per segment:

* A column that is non-null in **fewer than 1/20 of the segment's rows**
  (`present * 20 < row_count`) is not stored, except the standard `_src`, `_key` and `_fetched_at`.
* Instead, each row's non-null spilled values go into one **`_extra`** column (STR, last
  column) as a JSON object keyed by column name, in column order. A row with none is null.
  Values are spelled like `json.dumps(v, separators=(",", ":"), ensure_ascii=False)`:
  floats as Python `repr`, integers beyond i64 as plain numbers, and lists as the JSON-text
  strings flattening already produced. C++ and Python output is byte-identical (tested).
* `_extra` is omitted when every row is null (for example, when only all-null columns
  spilled). All-null columns therefore no longer appear at all.
* A payload with its own top-level `_extra` field disables the spill for that segment.
* C++ writes `_extra` with `encoding = zstd`, and Python's reference writer writes it raw.
* C++ also zstd-compresses every other generic **STR** column holding ≥ 4 KiB of text
  (smaller ones stay raw and zero-copy). DICT pools stay raw (~1% of a segment). Encoding
  choices never change decoded values, so Python's raw output still matches C++ value for value.
* Readers decompress a zstd blob on first access and keep it in a byte-bounded LRU
  (`binfile.BLOB_CACHE`, 256 MiB). A long-lived reader like the dashboard must not keep
  every segment's decompressed text forever.

Result on live samples: spill alone shrank Jetstream segments 6.4× (3.8× → 0.64× the raw JSON).
With text compression, Jetstream is 4.8× and Wikimedia 2.25× smaller than before, and the total
is **0.38×** the raw JSON. Encode speed was unchanged, and a full read is 4.6× faster (fewer columns). A field can be typed in one segment
and spilled in another. `Segment.to_pandas(columns=[…])` rebuilds a requested column
from `_extra` when it isn't stored.

### GH Archive layout in C++: hybrid

Full flattening produced 617 mostly-empty columns, and segments 1.7× *larger* than the raw
JSON. The hybrid layout is **8.8× smaller** than the JSON (2025-06-04 corpus). Every GH segment has
exactly these 20 columns, in this order:

| column | dtype | notes |
|---|---|---|
| `_src`, `_key` | DICT | |
| `_fetched_at` | TS_NS | header time column |
| `id` | I64 | GH's numeric-string id, parsed |
| `type` | DICT | `PushEvent`, `WatchEvent`, … |
| `created_at` | TS_NS | event time |
| `public` | BOOL | |
| `actor.id`, `repo.id`, `org.id` | I64 | `org.*` nullable |
| `actor.login`, `repo.name`, `org.login` | DICT | |
| `payload.action` | DICT | Issues/PR/Watch/… nullable |
| `payload.ref`, `payload.ref_type` | DICT | Push/Create/Delete, nullable |
| `payload.size` | I64 | PushEvent commit count, nullable |
| `payload.number` | I64 | `payload.number`, else `payload.issue.number` |
| `payload.pull_request.merged` | BOOL | nullable |
| `payload` | STR, **zstd** | the whole raw `payload` object as JSON, for drill-down |

Segments hold up to 250k rows (so about one segment per 2025-sized hour), and the payload
blob is capped at 2 GiB to keep its u32 offsets safe.
