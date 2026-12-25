# Further improvements

These are the known limitations of v0.1.0, and what would address each one.

## Storage

* **Segment compaction.** Each 5 s stream rotation becomes its own segment, so Wikimedia keeps ~1,700 small files.
  A background job could merge adjacent segments: it would need to union their columns and reconcile types that
  differ between segments, then publish the merged file before unlinking the inputs, as the contract already allows.
* **Retention by time, not only size.** At 0.36× the JSON, Jetstream's 2 GB cap now holds roughly 8 h. Caps
  expressed in hours would make history predictable across sources.
* **More hot fields for GH Archive.** For example, PR open and close timestamps would enable time-to-merge analytics
  without decompressing `payload`.

## Performance

* **Return memory after big batches.** A `malloc_trim(0)` after each GH Archive hour would give back the glibc
  high-water mark that the soaks show as RSS steps.
* **Column pruning in the dashboard.** The data browser loads every column of the newest segments. Loading only the
  selected columns, which the segment headers already make possible, would cut its memory and latency further.
* **Push instead of poll.** In watch mode the encoder waits up to 500 ms between staging scans. `inotify` would
  shave that from freshness.

## Reliability

* **Unified bad-input policy.** The C++ encoder skips malformed lines, while the Python reference quarantines the
  whole chunk. Pick one.
* **Alerting.** The supervisor already knows about restarts, a stale status, a growing backlog or a paused disk
  guard. Exporting these to Prometheus, or a webhook, would make it operable unattended.
* **Portability.** POSIX `mmap`/signals and `-march=native` tie the build to Linux and the build machine's CPU.
  A runtime-dispatched simdjson build and a Windows port of the I/O layer would lift both.

## Features

* **Query layer.** An Arrow or DuckDB adapter over the segment format would make the data queryable with SQL
  without copying it.
* **More sources.** For example, flight telemetry (OpenSky) or weather alerts, both from the original idea.
