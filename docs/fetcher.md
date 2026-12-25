# Go fetcher

**Repo:** [`Once-1296/fetcher_go`](https://github.com/Once-1296/fetcher_go) · standard library only, so there are no
third-party modules.

Go fits here because the job is waiting, not computing. Hundreds of requests and long-lived streams are
cheap as goroutines, and `net/http`, `crypto/tls` and `compress/gzip` cover everything needed.

```
fetcher -config data/run/fetcher.json [-once] [-v]
```

The orchestrator generates `fetcher.json` from `pipeline.toml`, so the configs can't drift.

## Sources

| kind | used for | how it resumes |
|---|---|---|
| `gharchive` | hourly GH Archive dumps (`YYYY-MM-DD-H.json.gz`) | `.done/<hour>` markers. Follows the newest published hour |
| `jetstream` | Bluesky firehose over **WebSocket** | `?cursor=<time_us>` rewound 5 s, capped by `max_replay` |
| `sse` | Wikimedia EventStreams | `Last-Event-ID` |
| `poll` | USGS GeoJSON feeds | fixed interval, `ETag` / `If-None-Match` |

* **Worker pool** for request/response sources, with a per-source rate limit (a one-token bucket: one request per
  1/rate seconds) and retries with exponential backoff.
* **Hand-rolled WebSocket client** (`internal/ws`): the RFC 6455 handshake, framing, masking, ping/pong and close,
  in about 300 lines, to stay dependency-free.
* **Streams** run one goroutine each. They reconnect with backoff, and a session that delivered events resets it.
  During a cursor replay the server drops fast readers every ~40–70 s, and escalating to a 1 min wait there would
  stall the catch-up.

## Staging

Each event becomes one envelope line, written to `<source>/<ns>-<key>.jsonl.tmp` and renamed when complete.
Stream chunks rotate every 5 s or 8 MiB, and that rotation is what sets end-to-end freshness (~5–6 s p95).
The resume cursor is written next to the chunks (`.cursor`) only after the chunk holding it is published, so a
crash re-delivers events rather than losing them.

## Operations

* **Disk guard:** checks free space and `data/` size every 10 s. While paused, archive jobs wait and streams
  disconnect.
* **Metrics:** JSON log lines on stderr. Every 5 s a `"metrics": true` line carries per-source records, bytes,
  reconnects, failures and upstream lag (now minus the event's own timestamp), plus wire throughput and guard state.

The upstream lag metric is how a replay is detected: the receive-time freshness looks perfect, but the
events can be hours old.
