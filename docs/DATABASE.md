# Database

Capture 3.11 keeps its captures in a Core Data store in its app group container,
shared with its extensions and `capture-cli`:

```
~/Library/Group Containers/group.capture.defaults/Library/Application Support/default.store
```

Beside it are the files Core Data keeps outside the store, and the search index
Capture builds from it:

```
.default_SUPPORT/_EXTERNAL_DATA/   attachment files
SearchIndex.sqlite                  Capture's search index, a GRDB database
```

## Opening

The store is in WAL mode, and recent writes live in `default.store-wal` until a
checkpoint. The server opens it read-only (`?mode=ro`), which reads the WAL through
the `-shm` file Capture leaves beside it. Only when there is no WAL at all, as in a
copy made with SQLite's `.backup`, does it fall back to `?immutable=1`, which skips
the WAL and so is never used while one exists. Every table is read in one
transaction. The search index is opened the same way.

The server never writes. The store keeps persistent history (the `ACHANGE` and
`ATRANSACTION` tables) that Capture's search index, Spotlight, and iCloud export
are built from, and CloudKit mirroring tables (`ANSCK*`); a foreign write would
bypass them. Writes go through [capture-cli](CLI.md).

Entity tables are found through `Z_PRIMARYKEY`, and column names are checked on
every load: a column a later version of Capture drops reads as null rather than
failing the read. Record what a new version changes here. A copy of the store
reports its own modification time, not Capture's last write.

## Entities

| Entity              | Table                | Read                                                       |
| ------------------- | -------------------- | ---------------------------------------------------------- |
| `Capture`           | `ZCAPTURE`           | Yes                                                        |
| `CaptureAttachment` | `ZCAPTUREATTACHMENT` | Yes, without the file contents                             |
| `CaptureList`       | `ZCAPTURELIST`       | Yes                                                        |
| `CaptureExportItem` | `ZCAPTUREEXPORTITEM` | Never: it holds API keys for Capture's export integrations |

Dates are Core Data's: seconds since 2001-01-01 UTC, as `REAL`.

### ZCAPTURE

| Column               | Served as                                                                                                   |
| -------------------- | ----------------------------------------------------------------------------------------------------------- |
| `ZCREATIONDATE`      | `creationDate`, and the `id` (below)                                                                        |
| `ZEDITDATE`          | `editDate`                                                                                                  |
| `ZSELECTEDSTARTDATE` | `startDate`; whole seconds                                                                                  |
| `ZCONTENT`           | `content`; NULL and empty both read as `""`                                                                 |
| `ZISARCHIVED`        | `isDeleted` (together with `ZDELETIONDATE`, below)                                                          |
| `ZDELETIONDATE`      | `isDeleted`: set when moved to Recently Deleted; NULL for active captures and captures archived before 3.11 |
| `ZLIST`              | `listName`, through `ZCAPTURELIST.Z_PK`                                                                     |
| `ZURLS`              | `urls`: an `NSKeyedArchiver` array of `NSURL`, served as absolute strings                                   |
| `ZPHONENUMBERS`      | `phoneNumbers`: an archived array of strings                                                                |
| `ZSEARCHTEXT`        | Not read: the content plus link text, superseded by the search index                                        |
| `ZIMAGEDATA`         | Not read                                                                                                    |
| `ZTEXTFORMATTING`    | Not read: rich text formatting added in Capture 3.11 (`ZCONTENT` stays plain text)                          |
| `ZORDERINDEX`        | Not read: manual order within a list, added in Capture 3.11                                                 |
| `ZALLORDERINDEX`     | Not read: manual order in All Captures, added in Capture 3.11                                               |

Capture 3.11 replaced Archive with Recently Deleted (30-day retention). `delete`
sets both `ZISARCHIVED` and `ZDELETIONDATE`, and `restore` clears both. Captures
archived before 3.11 keep `ZISARCHIVED = 1` with `ZDELETIONDATE = NULL` and never
expire; the server reports `isDeleted` as true when either column is set.

Capture fills `ZURLS` and `ZPHONENUMBERS` a moment after a capture is saved, and
some captures never get them. While the column is NULL, `capture-cli` finds links
and phone numbers in the content with `NSDataDetector`, without repeats, and so
does the server.

A capture has no UUID. Its identity is `ZCREATIONDATE`, and `capture-cli`'s `id` is
that value plus 978307200 (Unix seconds), printed in the shortest form that reads
back as the same double. The server builds ids the same way and compares them as
strings. Two captures made in the same instant would share an id; the server logs
it and refuses writes to that id.

### ZCAPTUREATTACHMENT

`ZCAPTURE` links to the capture. `ZNAME`, `ZCONTENTTYPEIDENTIFIER`,
`ZEXTRACTEDTEXT`, and `ZCREATIONDATE` are served as `name`, `contentType`,
`extractedText`, and `creationDate`. Attachments are numbered from 0 in Capture's
order — `ZORDERINDEX` (added in Capture 3.11) first, then creation — which is
`capture-cli`'s `--index`.

`ZFILEDATA` is never read whole. Core Data external storage starts the column with
a marker byte: `01` for bytes kept inline after it, `02` for the name of a file in
`.default_SUPPORT/_EXTERNAL_DATA/`. `byteSize` is the inline length or that file's
size, and null when the file is missing, as in a copy of the store without it.

### ZCAPTURELIST

`ZNAME` is the list's name and id; names are unique. `ZCREATIONDATE` and
`ZORDERINDEX` are served as `creationDate` and `orderIndex`. `ZORDERINDEX` stays
NULL until the user reorders lists; lists without one follow those with one, by
creation.

## Search index

`SearchIndex.sqlite` has one table, `captureSearchEntries(id REAL, text TEXT)`, with
a row per capture keyed by `ZCREATIONDATE`. Its text includes what the store lacks,
such as words recognized in an image, and `capture-cli list --query` searches it.
The server matches queries against it too, but does not serve it. When it is
missing or its layout changes, searches go on without it and the server logs why.
Capture updates it a moment after the store.
