# Server

Requires macOS 14+. Serves `POST /graphql`, `POST /mcp`, and `GET /metrics`.
`swift build -c release` produces `.build/release/capture-server`.

## Setup

launchd owns the sockets and starts the server on connection, including after
exit. Direct launch is refused. Use absolute executable/socket paths (`~` is not
expanded); Unix socket paths have a 104-byte limit. Adjust this LaunchAgent to
the installed binary and user, and create its socket directory:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.github.josh.capture-server</string>
  <key>ProgramArguments</key>
  <array><string>/usr/local/bin/capture-server</string></array>
  <key>Sockets</key><dict>
    <key>Listeners</key><dict>
      <key>SockPathName</key><string>/Users/you/Library/Application Support/capture-server/server.sock</string>
      <key>SockPathMode</key><integer>384</integer>
    </dict>
  </dict>
</dict></plist>
```

Save as `~/Library/LaunchAgents/com.github.josh.capture-server.plist`, then load:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.github.josh.capture-server.plist
```

## Access to Capture's data

Capture keeps its store, and the search index it builds from it, in its app group
container:

```
~/Library/Group Containers/group.capture.defaults/Library/Application Support/default.store
~/Library/Group Containers/group.capture.defaults/Library/Application Support/SearchIndex.sqlite
```

macOS protects another app's container. Give the executable launchd runs **Full
Disk Access** in System Settings > Privacy & Security; when a wrapper starts the
server, the grant belongs to the wrapper. A rebuilt ad-hoc signed binary is a new
executable to macOS and loses the grant; sign with a stable identity to keep it.

Without the grant, reads answer `NOT_AUTHORIZED` with a message naming the setting
and `capture_database_up` reports 0. The process does not exit, because launchd
would only start it again into the same refusal.

The server never writes to the store. See [Database](DATABASE.md).

## Writes

Every write runs `capture-cli`, the command-line tool inside Capture.app, which
saves through Capture's own data model so the app's search index, Spotlight, and
iCloud export see the change. It needs no grant of its own: the tool carries
Capture's entitlements. See [capture-cli](CLI.md).

## Sync

Only the Capture app syncs the store with iCloud; `capture-cli` cannot. While the
app is not running on the server's Mac, captures made on other devices do not
arrive and writes made through the server do not leave. The server never launches
Capture: keep it open on that Mac, and watch `capture_app_running` and the
freshness metrics in [Metrics](METRICS.md).

## Sockets

At least one `Sockets` label is required; each may hold multiple sockets. Use
`SockPathName`/`SockPathMode` for Unix or `SockNodeName`/`SockServiceName` for TCP.
Only `TailscaleServe` checks grants; other labels grant fixed access. Excluded
endpoints or missing grants return 403.

| Label            | Access                                                             |
| ---------------- | ------------------------------------------------------------------ |
| `Listeners`      | All endpoints. Restrict who can connect.                           |
| `Metrics`        | `/metrics` only.                                                   |
| `GraphQL`        | `/graphql`.                                                        |
| `MCP`            | `/mcp`.                                                            |
| `TailscaleServe` | Checks `Tailscale-App-Capabilities` for the configured capability. |

For `TailscaleServe`, a Unix socket with `SockPathName` and `SockPathMode` 384 is
recommended:

```sh
tailscale serve --bg --https=443 --accept-app-caps=example.com/cap/capture unix:/path/to/tailscale-serve.sock
```

`tailscaled` must run as root or as the socket's owner to open it. The sandboxed
Mac App Store build cannot use Unix sockets; use `SockNodeName=127.0.0.1`,
`SockServiceName=8173`, and an `http://127.0.0.1:8173` target instead. Any local
process can reach a loopback port and forge the capability header.

Capability grants are a list of objects mapping `graphql`/`mcp` to `r` or `rw`,
and `metrics` to `r`, under the configured capability key:

```json
{
  "example.com/cap/capture": [{ "graphql": "r", "mcp": "rw", "metrics": "r" }]
}
```

Combine grants using the greatest access per endpoint; omitted endpoints get none.
Unknown API names/levels, `metrics: "rw"`, malformed headers, or headers over
16 KiB deny access. Accept plain JSON or RFC 2047 UTF-8 Q-encoded header values.
Only a trusted Tailscale Serve proxy may reach this socket: the header is its
assertion of identity and access, not a credential the server verifies independently.

An `r` grant reads; every write needs `rw`.

No built-in authentication or TLS beyond socket access: keep direct sockets private
and use Tailscale Serve remotely.

## Configuration

Configuration comes only from the plist's `EnvironmentVariables`. Invalid values
prevent startup; other environment variables are ignored.

| Variable                           | Default         | Value                                                                        |
| ---------------------------------- | --------------- | ---------------------------------------------------------------------------- |
| `CAPTURE_TAILSCALE_APP_CAPABILITY` | None            | `domain/path`; required for `TailscaleServe`.                                |
| `CAPTURE_ALLOWED_ORIGINS`          | None            | Space-separated `http(s)://host[:port]` origins.                             |
| `CAPTURE_EXIT_WHEN_IDLE_SECONDS`   | Stay running    | 1–86400 seconds without open connections or a running write.                 |
| `CAPTURE_LOG_LEVEL`                | `info`          | Minimum: `trace`, `debug`, `info`, `notice`, `warning`, `error`, `critical`. |
| `CAPTURE_METRICS_INTERVAL_SECONDS` | `600`           | Delay after collection, 1–604800 seconds.                                    |
| `CAPTURE_DATABASE_PATH`            | Capture's store | Absolute path of a `default.store` to read instead, such as a copy.          |
| `CAPTURE_CLI_PATH`                 | The bundled CLI | Absolute path of the `capture-cli` to run for writes, such as a stand-in.    |
| `CAPTURE_CLI_TIMEOUT_SECONDS`      | `20`            | 1–45 seconds one `capture-cli` run may take before it is stopped.            |

With `CAPTURE_DATABASE_PATH` set and `CAPTURE_CLI_PATH` not, writes answer
`UNSUPPORTED_OPERATION`: the server is reading a copy, and the real `capture-cli`
would change the real store instead.

## HTTP

HTTP/1.1 supports concurrent requests, keep-alive, and chunked bodies. JSON POSTs
require `Content-Type: application/json` (415 otherwise). Bodies over 1 MiB,
including chunked uploads, receive 413.

Host is not validated. An unlisted `Origin` receives 403; allowed origins receive
CORS headers and OPTIONS preflight support. Configured origins cannot contain
paths, queries, fragments, or credentials; default ports are removed.
Repeated `Origin`, `Content-Type`, or `Tailscale-App-Capabilities` headers return
400 rather than choosing a value.

## Deadlines and recovery

GraphQL/MCP handlers have a 60-second deadline after the body is collected.
Expiry cancels their task and returns 504 without waiting for it to finish. A
write that has started `capture-cli` is not cut short: it finishes or times out
on its own (`CAPTURE_CLI_TIMEOUT_SECONDS`), and a write still queued behind others
when it could no longer finish in time is refused without running.

An independent watchdog checks the main actor every 10 seconds and exits with
status 1 after more than 120 seconds without a heartbeat, so launchd restarts a
stuck process. Store reads run on their own queue and do not hold the actor.
Idle exit counts open connections, including keep-alive connections, rather than
time since the last request, and waits for a running write.

## Errors

| Code                    | Meaning                                                                                       |
| ----------------------- | --------------------------------------------------------------------------------------------- |
| `INVALID_ARGUMENT`      | Invalid input, caught by the server or by `capture-cli`.                                      |
| `NOT_FOUND`             | No capture or list by that id or name, or no store at the configured path.                    |
| `ALREADY_EXISTS`        | A list already has that name.                                                                 |
| `NOT_AUTHORIZED`        | Full Disk Access is missing.                                                                  |
| `UNSUPPORTED_OPERATION` | `capture-cli` is not installed, or writes are refused because the server reads a copy.        |
| `LIMIT_REACHED`         | `capture-cli` refused an add because Capture's free tier is full.                             |
| `UPSTREAM_FAILED`       | `capture-cli` failed, timed out, or answered something unreadable; the change may have saved. |
| `INTERNAL`              | Unexpected failure, including a store that cannot be read.                                    |

## Limits

The store is read as a whole and kept as a snapshot. Every request compares the
size and modification time of the store, the search index, and their write-ahead
logs with the snapshot's and reloads when any changed; an unchanged snapshot is
still reloaded after five minutes, and every write reloads it.

Attachment contents are not served and cannot be added. Merging and splitting
captures, renaming or removing lists, and Capture's export integrations are not
available: `capture-cli` does not offer them.
