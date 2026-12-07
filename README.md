# Message Extract

Message Extract is a macOS app that exports your Messages conversations as plain
text or Markdown. It reads a copy of the Messages database in read-only mode, so
your actual message history is never touched.

I built it because I needed to get long Messages conversations into readable text
so I could review them away from my phone. Scrolling back through months of a
thread on a phone screen gets old fast.

## Install and run

You need macOS 14 or later and the Swift toolchain (Xcode or the Command Line
Tools).

```sh
git clone https://github.com/jscollins-dev/mac-os-message-extract.git
cd mac-os-message-extract
./build_app.sh
mv MessageExtract.app /Applications/
open /Applications/MessageExtract.app
```

On first launch the app walks you through granting Full Disk Access in System
Settings → Privacy & Security → Full Disk Access. macOS won't let any app read
`~/Library/Messages/chat.db` without it. Once access is granted, click Connect,
pick a conversation, and export.

## License

MIT. See [LICENSE](LICENSE).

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
