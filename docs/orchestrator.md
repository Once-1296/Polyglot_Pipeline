# Python orchestrator & dashboard

**Repo:** [`Once-1296/orchestrator_py`](https://github.com/Once-1296/orchestrator_py). It uses Python 3.12 managed by uv, with numpy,
pandas, Streamlit and zstandard.

Python fits here because this is glue and presentation: process control, a zero-copy reader over the
C++ output, and a dashboard built in a few hundred lines.

```sh
polyglot run                  # fetcher + encoder + dashboard under the supervisor
polyglot status               # print data/run/status.json
polyglot bench --impl cpp     # encoders on the frozen 2025-06-04 GH Archive day
polyglot soak --duration 6h   # sample a running pipeline; then `polyglot soak-report`
```

## Supervisor

It starts each child with a generated config, restarts crashed children with exponential backoff (reset once a child
stays up for a minute), parses their JSON logs, and writes `status.json` with RSS, CPU, staging backlog, disk and
fetcher metrics. The dashboard and soak tooling never touch processes. They only read that file, so
Streamlit's rerun-everything model can't spawn duplicates.

## Zero-copy segment reader

`polyglot.binfile.Segment` maps a file with `mmap`, and each column becomes a `numpy.frombuffer` view: no parsing,
no copies. Validity bitmaps become pandas nullable arrays, DICT columns become `Categorical`, and zstd text is
decompressed on first access into a byte-bounded LRU (256 MiB). A `Dataset` tracks a directory of segments
and picks up new files on `refresh()`. Columns that were spilled into `_extra` are rebuilt when you ask for them by
name.

`polyglot.pyencoder` is a pure-Python encoder with the same CLI as the C++ one. It's the benchmark baseline and the
executable spec for the generic layout.

## Dashboard

The **Pipeline** tab shows the machine's two hard limits (disk and network), the staging backlog, and a live
per-source table. Its `rows/s` column comes from freshly published segments, and upstream lag shows whether
a stream is live or replaying.

![Pipeline tab](img/dashboard-pipeline.png)

Below it, a data browser shows any source over a time window: the newest ~50k rows as a table, a chart, or a
map. Here are 4.9M Bluesky rows across 1,768 segments, with the newest 52k loaded in ~250 ms:

![Jetstream data browser](img/data-jetstream.png)

Sources with coordinates get a map. These are USGS earthquakes from the last hour's feeds, deduplicated by event `id`
to their latest revision:

![USGS earthquakes on a map](img/map-usgs.png)

The **GH Archive analytics** tab aggregates the hybrid columns with numpy: events over time, the event mix per
hour, top types, most active repos and the PR merge rate. On the frozen corpus day it aggregates 3.6M events in
about 3 s:

![GH Archive analytics on the 2025-06-04 corpus day](img/gh-analytics.png)

## Soak testing

`polyglot soak` samples a running pipeline every 30 s: process RSS and CPU, backlog, disk, freshness, upstream
lag, and every encoded chunk. `soak-report` turns that into stats and verdicts (leaks, restarts, growing
backlog, stale streams). It treats **catch-up** separately. A stream more than 120 s behind upstream is replaying
after downtime, so those samples are left out of the freshness and memory-growth figures, and each catch-up
episode is reported on its own.
