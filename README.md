# capture-server

A Swift HTTP server for the notes in [Capture](https://sir.studio/capture) on macOS,
through GraphQL and MCP, with Prometheus metrics for capture counts and how current
the store is. It reads Capture's store directly and never writes to it; every
change goes through `capture-cli`, the command-line tool bundled with Capture.

| Endpoint        | Documentation                                              |
| --------------- | ---------------------------------------------------------- |
| `POST /graphql` | [GraphQL](docs/GRAPHQL.md), [schema](docs/capture.graphql) |
| `POST /mcp`     | [MCP](docs/MCP.md), [tool catalog](docs/mcp-tools.json)    |
| `GET /metrics`  | [Metrics](docs/METRICS.md), [example](docs/metrics.prom)   |

## Running

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.github.josh.capture-server</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/capture-server</string>
  </array>
  <key>Sockets</key>
  <dict>
    <key>Listeners</key>
    <dict>
      <key>SockPathName</key>
      <string>/Users/you/Library/Application Support/capture-server/server.sock</string>
      <key>SockPathMode</key>
      <integer>384</integer>
    </dict>
  </dict>
</dict>
</plist>
```

Capture 2.15 or later must be installed in `/Applications` for writes. See
[Server](docs/SERVER.md) for setup, the macOS grant it needs, sockets, and
configuration.
