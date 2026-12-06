# MCP

`POST /mcp` accepts one JSON-RPC 2.0 message using protocol `2025-11-25`.
Supports `initialize`, `ping`, `tools/list`, `tools/call`, and accepted notifications
(HTTP 202). GET returns 405. Stateless: no session header, SSE stream, server
requests, or resumability.

Send `Content-Type: application/json`, `Accept: application/json, text/event-stream`,
and, after initialization, `MCP-Protocol-Version: 2025-11-25`.

```sh
curl --unix-socket /path/to/server.sock http://localhost/mcp \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"example","version":"1"}}}'
```

`tools/list` returns current descriptions and input/output schemas; the
[catalog](mcp-tools.json) is an export. Read tools carry `readOnlyHint: true`, so
an `r` grant is enough for them; the rest need `rw`. Every tool carries
`openWorldHint: false`: the store and `capture-cli` are on this Mac.

## Tools

| Tool                 | Returns                                                                   | Hints                   |
| -------------------- | ------------------------------------------------------------------------- | ----------------------- |
| `captures_search`    | A page of captures matching a filter, newest first unless ordered.        | read-only               |
| `captures_get`       | One capture by `id` with its attachments' details, or null.               | read-only               |
| `captures_summary`   | Counts, how current the store is, and whether Capture is running to sync. | read-only               |
| `lists_list`         | The lists, in Capture's order.                                            | read-only               |
| `captures_add`       | Adds a capture; returns it as stored.                                     | not idempotent          |
| `captures_update`    | Changes content, list, or start date; returns it as stored.               | destructive, idempotent |
| `captures_archive`   | Archives a capture.                                                       | idempotent              |
| `captures_unarchive` | Returns an archived capture to the inbox or its list.                     | idempotent              |
| `captures_delete`    | Deletes a capture permanently; returns it as it was.                      | destructive, idempotent |
| `lists_add`          | Adds a list.                                                              | idempotent              |

Captures carry the same fields as the GraphQL `Capture` type, with the same
[forms](GRAPHQL.md#captures). `captures_search` items leave out the attachment
list, as `capture-cli list` does; `captures_get` has it. Archived captures are
included unless `filter.isArchived` is false.

`captures_update` is marked destructive because new content replaces the old
entirely: read the capture first and send all of it, edited. Writes follow the
[rules of the GraphQL mutations](GRAPHQL.md#writes): checked first, run through
`capture-cli`, never retried.

## Inputs and results

Reject unknown argument fields and explicit null anywhere in tool arguments,
including nested values; omit optional inputs instead. Pagination cursors are
decimal offsets, not snapshots: keep filters, ordering, and limit unchanged, and
expect concurrent changes to affect later pages.

Optional values are omitted when absent. A missing item is null in `captures_get`
results.

Successful calls return `structuredContent` and matching JSON text. Tool failures
set `isError: true` and omit `structuredContent`. Application errors return JSON
text shaped as `{"error":{"code":"...","message":"..."}}`; permission denials
return plain text. See [error codes](SERVER.md#errors).
Unknown tools and protocol/dispatch failures use JSON-RPC errors instead of tool
results. A successful HTTP response alone does not establish tool success.
