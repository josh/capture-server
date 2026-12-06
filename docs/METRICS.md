# Metrics

`GET /metrics` serves health, `capture-cli` usage, and cached capture counts in
Prometheus text format 0.0.4. [metrics.prom](metrics.prom) is a synthetic example
of every metric, type, label, and help text; see the
[format specification](https://prometheus.io/docs/instrumenting/exposition_formats/).

Metric names, labels, and label values are a contract with dashboards and do not
change. Labels never carry content or list names, which are the user's own words.

## Counts

| Metric                      | Labels               |
| --------------------------- | -------------------- |
| `capture_captures_count`    | `archived`, `listed` |
| `capture_lists_count`       |                      |
| `capture_attachments_count` |                      |

`capture_captures_count` has four series, `archived` and `listed` each `true` or
`false`, zeros included. They partition the captures, so they can be summed;
`archived="false"` is what Capture shows in the inbox and the lists, and
`archived="false",listed="false"` is the inbox alone.

## Freshness

| Metric                                        | Meaning                                            |
| --------------------------------------------- | -------------------------------------------------- |
| `capture_app_running`                         | 1 while the Capture app runs on this Mac.          |
| `capture_latest_creation_timestamp_seconds`   | When the newest capture was made.                  |
| `capture_latest_edit_timestamp_seconds`       | When a capture was last changed.                   |
| `capture_database_modified_timestamp_seconds` | When Capture's store was last written on this Mac. |
| `capture_observation_timestamp_seconds`       | When the counts were read.                         |

Only the Capture app syncs the store with iCloud. While `capture_app_running` is 0,
captures from other devices do not arrive and writes made here do not leave. The
store's modification time also moves on `capture-cli` writes and iCloud
bookkeeping, so the content timestamps are the better sign that captures are
still arriving. The two `latest` gauges are omitted while the store has no
captures.

## Health and capture-cli

`capture_database_up` is 1 when the last read of the store succeeded; it is 0
while Full Disk Access is missing.

`capture_cli_available` is 1 when `capture-cli` is installed where the server runs
it for writes.

`capture_cli_invocations_total{command,outcome}` counts `capture-cli` runs:
`command` is `add`, `update`, `archive` (unarchive included), `delete`, or
`add_list`, and `outcome` is `ok`, `rejected` when `capture-cli` refused with an
error code, `error` when it failed another way, or `timeout`. Every combination is
emitted. Writes the server refuses before running `capture-cli` are not counted.

## Refresh

Collect at startup, then wait `CAPTURE_METRICS_INTERVAL_SECONDS` (default 600)
after each collection. Scrapes do not trigger collection. Counts remain available
during refresh and may lag by the interval plus collection time.

Before the first success or after failure, omit the capture gauges; health and
`capture-cli` metrics remain. Failures clear previous counts and retry after
min(60 seconds, interval), doubling up to the interval. Counters cover the current
process and restart from zero.
