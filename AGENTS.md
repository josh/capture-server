# Agents

- Never write to Capture's store or its search index, and never open either any way but read-only. The store's persistent history feeds Capture's search index, Spotlight, and iCloud export; a foreign write bypasses it. Every write goes through `capture-cli`.
- Never read the `ZCAPTUREEXPORTITEM` table; it holds API keys for Capture's export integrations.
- `.snapshot/` holds a copy of a real store for development, with the user's notes. Never commit it, `capture-cli` output, or rows from either. Examples in docs use made-up captures.
- Develop against the copy by setting `CAPTURE_DATABASE_PATH` in a dev LaunchAgent; reading the real container needs Full Disk Access for the binary, and a rebuilt binary is ad-hoc signed and loses it. Copy `SearchIndex.sqlite` and `.default_SUPPORT/` beside the store for search and attachment sizes. The server refuses writes while it reads a copy, unless `CAPTURE_CLI_PATH` names a stand-in.
- A live write creates, changes, or permanently deletes a real capture that syncs to the user's devices, and only the Capture app can remove a list. Never run one without the user's go-ahead for that write. Test error handling against a stand-in through `CAPTURE_CLI_PATH`, never by provoking the real CLI.
- The server never launches or activates Capture. `capture_app_running` and the freshness metrics make a store that is not syncing visible instead.
- Table and column names move between Capture versions; resolve them at runtime as `Shared/CaptureStore.swift` does, and record what a new version changes in `docs/DATABASE.md`.
- API fields follow `capture-cli`'s JSON field names and agree with its values. Check a change against `capture-cli list --include-archived` output taken at the same time as the snapshot.
- Metric names, labels, and label values are a contract with dashboards. Do not rename or relabel them, and never put list names or content in a label.
- Prefer existing dependencies. Do not add permanent unit/integration tests unless requested.

Regenerate the GraphQL schema and MCP tool catalog after changing either:

    swift run capture-server --dump-graphql-schema >docs/capture.graphql
    swift run capture-server --dump-mcp-tools >docs/mcp-tools.json
    prettier --write docs/capture.graphql docs/mcp-tools.json
