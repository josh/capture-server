# GraphQL

`POST /graphql`. The [schema](capture.graphql) documents types, fields, inputs, and
validation. Queries and six mutations; no subscriptions.

```sh
curl --unix-socket /path/to/server.sock http://localhost/graphql \
  -H 'Content-Type: application/json' \
  --data '{"query":"{ captures(filter: {isArchived: false}, limit: 10) { totalCount items { id content creationDate listName urls } } }"}'
```

The endpoint follows [GraphQL over HTTP](https://http-spec.graphql.org/September2026/).
Responses use `application/graphql-response+json` when Accept allows it or is absent,
else `application/json` on 2xx; Accept without either returns 406.

Null `variables`/`operationName` mean absent. Request errors carry no `data`: a body
that is not JSON or a document that does not parse returns 400; a malformed envelope,
failed validation, an ambiguous operation, or variables that do not coerce return 422.
A mutation over a read-only grant returns 403. Other methods return 405 with
`Allow: POST`. Execution errors use HTTP 200 with `data` and `errors`; clients must
inspect the body, and `errors[].extensions.code` carries the
[error code](SERVER.md#errors).

## Reads

Within a request the store is read once, so every field and alias sees the same
copy. Fields follow `capture-cli`'s JSON: the same names, and values that agree
with it.

`captures` filters and sorts before pagination. `limit` is 1–100 (default 50),
`offset` is nonnegative, and an offset beyond the end returns an empty page with
the full matching count. Pages across requests have no shared snapshot. Filter
criteria intersect.

- **Archived captures are included** unless `isArchived` is `false`, unlike
  `capture-cli list`, which leaves them out by default. `isArchived: false` is the
  inbox and the lists.
- `query` is case-insensitive text in the content, a link, the list name, an
  attachment's name or recognized text, or the text Capture's own search index
  holds for the capture, such as words in an image. It finds what
  `capture-cli list --query` finds.
- Date bounds are an RFC 3339 timestamp, or `YYYY-MM-DD` for that day's start in
  the server's zone; `From` is inclusive and `Before` exclusive. A capture without
  a start date matches no start bound.

Captures sort newest first by creation, as `capture-cli` lists them. `orderBy`
sorts by `CREATION_DATE`, `EDIT_DATE`, or `START_DATE`, latest first unless
`direction` is `ASC`. Missing values sort last in either direction, and ties use
creation, newest first.

`capture` takes an `id` and returns null when none matches. `lists` returns the
lists in Capture's order, optionally narrowed by `query`.

## Captures

`id` is `capture-cli`'s: the capture's creation time in Unix seconds, such as
`1762539826.940767`. Capture has no other identity. Copy ids from reads; never
build one.

Dates are `DateTime` instants in UTC with milliseconds. `capture-cli` prints whole
seconds, so the two agree to the second. `content` is empty for a capture that
holds only an attachment.

`urls` and `phoneNumbers` are what Capture stored after finding them in the
content. Until it has, they are found in the content the same way `capture-cli`
does, so the two agree.

`attachments` lists files oldest first; `index` is `capture-cli`'s `--index`.
Their contents are not served. `byteSize` is null when the file cannot be found
beside the store.

## Writes

Mutations run [`capture-cli`](CLI.md) and return the result as read back from the
store, the same type a query returns. They need a write grant.

```graphql
mutation {
  addCapture(input: { content: "Call the plumber about the leak" }) {
    id
    creationDate
  }
}
```

| Mutation           | Does                                                                     |
| ------------------ | ------------------------------------------------------------------------ |
| `addCapture`       | Adds a capture to the inbox, or to an existing list.                     |
| `updateCapture`    | Changes the content, list, or start date. Content replaces the old text. |
| `archiveCapture`   | Archives a capture.                                                      |
| `unarchiveCapture` | Returns an archived capture to the inbox or its list.                    |
| `deleteCapture`    | Deletes a capture permanently and returns it as it was.                  |
| `addList`          | Adds a list. Only the Capture app can rename or remove one.              |

Inputs are checked before `capture-cli` runs:

- Content is kept exactly as given, newlines and leading dashes included, but must
  contain text, no NUL, and at most 262144 bytes.
- `listName` must name an existing list.
- `clearList` and `clearStartDate` remove a value and cannot be combined with
  `listName` and `startDate`.
- `startDate` is an RFC 3339 timestamp with an offset; Capture keeps whole seconds.

Capture keeps no trash, so prefer `archiveCapture` to `deleteCapture`. Nothing is
retried. When `capture-cli` fails partway, the error says the change may have been
saved; read the capture before trying again. Other devices see a change only once
the Capture app on the server's Mac syncs it; see [Server](SERVER.md#sync).
