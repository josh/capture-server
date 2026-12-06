# capture-cli

Capture bundles a command-line tool that reads and writes its data and answers in
JSON:

```
/Applications/Capture.app/Contents/Helpers/CaptureCLI.app/Contents/MacOS/capture-cli
```

It is not a client of the running app. It is a second, sandboxed front end to the
same store, signed into Capture's app group, that saves through Capture's own data
model. Its changes therefore land in the store's persistent history, where the app
picks them up for its search index, Spotlight, and iCloud export. Nothing else
outside Capture can do that, which is why the server reads the store itself but
writes only through `capture-cli`. It works with the app quit, but only the app
syncs with iCloud.

## Commands the server runs

| Write              | Command line                                                                                             |
| ------------------ | -------------------------------------------------------------------------------------------------------- |
| `addCapture`       | `add --content TEXT [--list NAME]`                                                                       |
| `updateCapture`    | `update --id ID [--content TEXT] [--list NAME \| --clear-list] [--start-date ISO \| --clear-start-date]` |
| `archiveCapture`   | `archive --id ID`                                                                                        |
| `unarchiveCapture` | `archive --id ID --unarchive`                                                                            |
| `deleteCapture`    | `delete --id ID`                                                                                         |
| `addList`          | `add-list --name NAME`                                                                                   |

Each value is its own argument, without a shell. `capture-cli` takes the argument
after an option as its value even when it starts with `-`, so content such as a
`- [ ] milk` checklist arrives intact. Stdin is empty, since `capture-cli` would
read it as an attachment, and the server's own `CAPTURE_*` variables are removed
from its environment. Start dates are passed as whole seconds in UTC, such as
`2026-10-23T16:00:00+00:00`.

## Order and time

Writes run one at a time, in arrival order. A write waits for the ones ahead of it
only while it can still finish inside the 60-second request deadline; past that,
it is refused without running. A run that takes longer than
`CAPTURE_CLI_TIMEOUT_SECONDS` (default 20) is stopped, then killed two seconds
later. A run that has started is never cut short because its request ended.

Nothing is retried. A run that timed out, crashed, or answered something
unreadable may have saved its change, so the error says to read the capture
before trying again.

## Answers

`capture-cli` answers `{"ok": true, "data": ...}`, or `{"ok": false, "error":
{"code", "message"}}` with a nonzero exit. After `ok`, the server reads the
capture back from the store and returns that; an add takes the new capture's `id`
from `data`. Error codes map to the server's:

| capture-cli                                                              | Server             |
| ------------------------------------------------------------------------ | ------------------ |
| `captureNotFound`, `listNotFound`, `attachmentNotFound`                  | `NOT_FOUND`        |
| `emptyContent`, `emptyListName`, `nothingToUpdate`, `invalidUsage`       | `INVALID_ARGUMENT` |
| `listExists`                                                             | `ALREADY_EXISTS`   |
| `limitReached`                                                           | `LIMIT_REACHED`    |
| `persistenceError`, `encodingFailed`, `attachmentUnreadable`, and others | `UPSTREAM_FAILED`  |

The message is `capture-cli`'s own. The server checks most of these first, so a
refusal from `capture-cli` is rare; `invalidUsage` means the server built a command
line `capture-cli` no longer accepts, and is logged as a warning.

Logs carry the command, outcome, duration, exit status, and error code of each
run, never its arguments or output, which hold the user's notes.

## Testing

`CAPTURE_CLI_PATH` runs any executable in place of `capture-cli`. Test error
handling with a stand-in script that prints the envelope for the case at hand,
crashes, hangs, or floods its output, never by provoking the real tool. While
`CAPTURE_DATABASE_PATH` names a copy of the store, writes are refused unless
`CAPTURE_CLI_PATH` is set, so a development server cannot change the real store.
