# Where it can be used

The pipeline is small enough to run on a laptop, but its shape (fetch → stage → encode → mmap) is the
same one behind larger ingestion systems. Ways to use it:

## As-is

* **Developer-activity analytics.** GH Archive's hybrid columns answer questions like "which repos are
  hottest this hour?", "what share of pull requests get merged?" or "what is the event mix by hour?" in seconds,
  over millions of events.
* **Social and open-knowledge monitoring.** Bluesky's firehose and Wikipedia's recent changes, kept for hours
  under a fixed disk budget, ready for trend detection, bot spotting or language and topic breakdowns.
* **Hazard dashboards.** USGS earthquake feeds, deduplicated to their latest revision and shown on a map.

## As a template

* **Any JSON feed into columnar storage.** Add a `[[sources]]` entry in `pipeline.toml` (a poll URL, an SSE or
  WebSocket stream, or an hourly archive) and the generic layout handles it with no schema work.
* **Edge or single-node ingestion.** Disk budgets, retention, back-pressure through the staging directory, and
  resumable cursors make it fit where a Kafka + Spark stack is too heavy: a lab machine, a VM, an IoT gateway.
* **A reference for file-based IPC.** Atomic publish via rename, immutable segments safe to `mmap`, and
  at-least-once delivery with content-hash dedupe are patterns that carry over to many multi-process systems.

## For learning and benchmarking

* **Polyglot systems design.** Each language does what it's best at, and the contract between them is a
  documented, tested file format.
* **Performance engineering.** The frozen corpus, the `bench` command and three interchangeable encoders
  (Python, C++ generic, C++ hybrid) make it a ready-made testbed for SIMD parsing, column layouts and compression.
* **Reliability testing.** The soak recorder and its phase-aware report show how to tell leaks, replays and
  outages apart in long-running services.
