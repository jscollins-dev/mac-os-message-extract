# Message Extract

Message Extract is a macOS app that exports your Messages conversations as plain
text or Markdown. It reads a copy of the Messages database in read-only mode, so
your actual message history is never touched.

I built it because I needed to get long Messages conversations into readable text
so I could review them away from my phone. Scrolling back through months of a
thread on a phone screen gets old fast.

![A conversation open in Message Extract](docs/screenshots/conversation.png)

## Screenshots

Every name, number and message in these is made up. They come from a fake
Messages database that `scripts/demo/screenshots.sh` builds and captures, so
you can regenerate them after a UI change.

| | |
|---|---|
| ![Searching inside a conversation](docs/screenshots/search.png) | ![Export options](docs/screenshots/export.png) |
| Search inside a conversation | Export as plain text or Markdown |
| ![A group chat](docs/screenshots/group-chat.png) | |
| Group chats show who said what | |

First launch walks you through setup:

| | | |
|---|---|---|
| ![Welcome](docs/screenshots/onboarding-1-welcome.png) | ![Full Disk Access step](docs/screenshots/onboarding-2-full-disk-access.png) | ![Contacts step](docs/screenshots/onboarding-3-contacts.png) |
| ![Contacts connected](docs/screenshots/onboarding-4-contacts-connected.png) | ![Search tip](docs/screenshots/onboarding-5-tip-search.png) | ![Export tip](docs/screenshots/onboarding-6-tip-export.png) |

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

## Repo layout

The app is in `Sources/` and `Tests/`. The `.claude`, `.codex`, `.cursor`, `.gemini` and `.github/prompts` folders, `AGENTS.md`, and the empty `apps`, `integrations`, `knowledge`, `journal` and `projects` folders are the AI tooling I work with. You can ignore them.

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
