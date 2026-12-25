# How it fits together

The processes never talk to each other directly. Each hands off to the next through a directory with
exactly one writer and one reader. The byte-level contract is
[`contracts/FORMAT.md`](https://github.com/Once-1296/Polyglot_Pipeline/blob/main/contracts/FORMAT.md),
and every part is tested against it.

```mermaid
sequenceDiagram
    participant G as Go fetcher
    participant S as data/staging/
    participant C as C++ encoder
    participant T as data/segments/
    participant P as Python reader
    G->>S: write chunk.jsonl.tmp
    G->>S: rename → chunk.jsonl (atomic publish)
    C->>S: poll, read chunk (gzip or plain)
    C->>T: write seg-….bin.tmp, rename → seg-….bin
    C->>S: delete the consumed chunk
    C->>T: delete the oldest segments over budget
    P->>T: mmap seg-….bin (immutable: never rewritten)
```

## Why files

* **Crash safety for free.** Everything is published with write-to-`.tmp` then `rename(2)`, so a reader
  never sees a half-written file. A segment is never modified after its rename, which means a reader's `mmap`
  can't be invalidated under it.
* **Back-pressure is visible.** The staging directory *is* the queue: its depth is the dashboard's
  "Staging backlog", and growth means the encoder is falling behind.
* **Each part is swappable.** The Python reference encoder takes the same CLI and produces the same
  segments as the C++ one (tested value for value), so benchmarks can swap them freely.

## Contract 1: staging chunks (Go → C++)

One JSON envelope per line:

```json
{"src":"jetstream","key":"1766600000123456","fetched_at_ns":1766600000123456789,"payload":{…}}
```

* Request/response sources (`poll`, `gharchive`) write one file per fetch. Streams (`sse`, `jetstream`) rotate
  every 5 s or 8 MiB.
* GH Archive chunks stay **gzip** (~7× smaller on disk), and the encoder decompresses them with libdeflate.
* Delivery is **at-least-once**. Streams resume from a cursor rewound a few seconds, and the encoder drops
  byte-identical replays by hashing the payload. Natural keys turned out not to be unique: one Bluesky commit
  emits several records sharing `(did, time_us)`.

## Contract 2: segments (C++ → Python)

A columnar file: a 64-byte header, a 96-byte descriptor per column, then 8-byte-aligned data, aux and validity
sections, so `numpy.frombuffer` views them without copying.

| dtype | storage |
|---|---|
| `I64`, `F64`, `BOOL`, `TS_NS` | fixed-width arrays plus a validity bitmap |
| `STR` | `u32` offsets + UTF-8 blob, optionally one **zstd** frame |
| `DICT` | `u32` codes into a pooled string table (low-cardinality strings) |

Two layouts:

* **GH Archive hybrid:** 20 typed columns (ids, type, actor, repo, org, action, ref, merged, …) plus the raw
  `payload` as one zstd column for drill-down. That's 8.8× smaller than the JSON.
* **Generic** (streams and polls): every JSON path is flattened to a column, with types inferred per segment.
  Columns present in < 5% of rows are **spilled** into one `_extra` JSON column, and text columns of 4 KiB or more are
  zstd-compressed. Without this, Jetstream's ~150 sparse columns made segments 3.8× *larger* than the JSON.

## Supervision and limits

The Python supervisor starts the fetcher, encoder and dashboard, restarts a crashed child with exponential
backoff, and writes `data/run/status.json` every few seconds: per-process RSS and CPU, staging backlog,
disk usage, and the fetcher's metrics. Everything else (the dashboard, the soak recorder) reads that file.

Two physical limits are enforced in the pipeline itself:

* **Disk:** the fetcher pauses when `data/` exceeds its 20 GB budget or free disk drops below 10 GB.
  Streams disconnect and later resume losslessly from their cursor. The encoder deletes each source's oldest
  segments to stay within per-source retention caps.
* **Network:** the link tops out at ~11 MB/s, so the fetcher counts bytes at the TCP connection and the
  dashboard shows it live. Jetstream's `max_replay` stops a long downtime from turning into hours of replay at
  link speed.
