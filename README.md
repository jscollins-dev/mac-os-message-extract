# Message Extract

Message Extract reads a macOS Messages `chat.db` copy in read-only mode and
exports conversations as plain text or Markdown.

## Developer notes

Conversation rows are loaded with keyset cursors made from the raw `message.date`
and `message.rowid`. The UI keeps at most five hydrated pages and 2,000 messages;
search, counts, ranges, and exports scan SQLite in bounded batches instead of
depending on the rendered window. The `MessageRepository` actor owns the copied
SQLite connection and rejects work from an old database generation.

Synthetic SQLite fixtures live in
`Tests/MessageExtractTests/MessageDatabaseTests.swift`. They cover equal-date
ordering, bidirectional and centered paging, reaction hydration, attributed-body
fallbacks, direction filters, range counts, bounded search continuation,
cancellation, generation rejection, and atomic TXT export.

Run verification from the repository root:

```sh
scratch="$(mktemp -d /tmp/message-extract-spm.XXXXXX)"
swift build --scratch-path "$scratch"
swift test --scratch-path "$scratch"
swift test --filter MessageDatabaseTests --scratch-path "$scratch"
git diff --check
```
