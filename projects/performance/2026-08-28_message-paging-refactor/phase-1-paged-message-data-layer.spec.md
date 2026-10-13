# Phase 1: Paged Message Data Layer

## Ask

Replace `MessageDatabase.loadMessages(for:limit:)` and its eager full-history follow-up with a paginated, read-only SQLite message data layer. Fetch the newest page first, fetch older pages only when requested, keep SQLite work off the main thread, and make page loads cancelable when the conversation changes.

Keep the existing SwiftUI appearance and behavior, including All / Sent / Received filtering, whole-conversation search, range selection, full and range export, TXT and Markdown options, labels, timestamps, date headers, service labels, 1:1 and group conversations, reactions, attributed-body text, and attachments.

Represent selection by stable message boundaries instead of loaded arrays. Search, range selection, and export must work across messages that have not been rendered. Full and range export must read SQLite in bounded batches and write incrementally.

## Behavior

### Paging contract

- Add a `MessageCursor` value containing the raw stored `message.date` and `message.rowid`. `ChatMessage` carries its cursor alongside its existing rowid identity.
- Name the result `MessageWindow`. It contains chronological messages, the oldest and newest cursors, `hasOlder`, and `hasNewer`.
- Expose four keyset operations: `loadNewestWindow`, `loadOlderWindow(before:)`, `loadNewerWindow(after:)`, and `loadWindow(around:)`. The around-cursor operation returns a centered window containing the target when possible, with both directions available afterward.
- Every directional query fetches `pageSize + 1` primary rows to derive the corresponding `hasOlder` or `hasNewer` flag without `COUNT(*)`. The target page size is about 400 and is capped at 500.
- The newest query uses `ORDER BY m.date DESC, m.rowid DESC`, hydrates the bounded result, and reverses it for chronological rendering. Older and newer queries use strict tuple predicates over `(m.date, m.rowid)` and never use `OFFSET`.
- Page boundaries use primary display candidates, not reaction rows. Reaction rows for the window's message GUIDs are hydrated separately and ordered by raw date then rowid before collapsing additions and removals. A reaction remains correct even when its stored row is outside the visible window.
- Attachments and attributed-body text retain the current decoding and fallback behavior. Existing reaction collapsing, sender resolution, object-replacement cleanup, and empty-message omission remain in the shared hydrator.

### SQLite ownership and cancellation

- Move raw SQLite ownership into a dedicated `MessageRepository` actor (or an equivalent serialized database executor). The actor owns the read-only connection and is the only code allowed to touch its `OpaquePointer`; `MessageDatabase` owns main-actor UI state and does not expose the pointer.
- Preserve the existing consistent temporary database copy, open it read-only, and increment a database-generation token whenever the selected database file changes. Each query captures that generation and the conversation identity. Results publish only if both still match when the task completes.
- Page, search, count, and export operations check `Task.isCancelled` during row iteration and between hydration batches. Cancellation closes or abandons the operation without publishing partial data. No database write is introduced.

### UI behavior

- Selecting a conversation clears the old window, cancels its task, and loads only the newest window. The current two-stage load still performs a full query at `ContentView.swift:209-240`; the second query is removed.
- Keep a bounded five-page window, with a target maximum of 2,000 hydrated messages. Loading older pages prepends and evicts the farthest newer page when necessary. Loading newer pages appends and evicts the farthest older page. Cursor-only range endpoints survive eviction, while range highlighting applies only to currently loaded messages.
- A top sentinel requests an older window only when the user reaches the top. A bottom request is used after an around-cursor search jump or when the user reaches the bottom of a window with `hasNewer`. A guard prevents duplicate requests and stops at either boundary. Prepending or appending preserves the visible anchor.
- The jump-to-bottom control always calls `loadNewestWindow` when the true newest window is not loaded, then scrolls to its last message. The existing newest-at-bottom initial scroll, date headers, reactions, attachments, and visual layout remain in place (`MessageListView.swift:173-244`).
- Direction filtering is part of the window, search, count, range, and export query. Changing the filter cancels the old window task, clears range selection, and reloads the newest window without materializing the unfiltered conversation.
- Changing the contact or database file cancels work, clears range selection and search state, and increments the relevant generation token. Changing only the search text does not clear cursor range endpoints, so search can locate the second endpoint; clearing search preserves the selected range.
- The message count shown in the toolbar comes from the database count for the active filter. Loaded-window state is not treated as the conversation total.

### Search and selection

- Search is debounced as it is now, but scans the whole conversation in keyset-ordered batches instead of filtering only the loaded array. Matching text includes decoded attributed-body text.
- Search returns a bounded `SearchWindow` of at most 200 matches, with a continuation cursor and `hasMore`. The UI never accumulates every match in SwiftUI memory. Additional result windows are requested only when the user asks to continue, and stale work is rejected by a monotonically increasing search-generation token.
- Search row iteration checks cancellation for every stepped row and after each bounded result batch. The search implementation has no persistent FTS cache in this phase.
- Choosing a search result loads a bidirectional window around that cursor, clears the search display, and uses the existing jump/highlight behavior. Newer pages remain available after the jump.
- A range stores two cursors, normalizes them lexicographically by raw date then rowid, and includes both endpoints. It does not retain or build an array of all messages. The current implementation instead resolves date bounds against `allMessages` and filters that array (`MessageListView.swift:393-419`), which is replaced.
- A range selected from endpoints far apart includes every matching message between them, including messages never rendered. Range highlighting is applied only to messages currently loaded.

### Export behavior

- Define an export selection for the current direction filter, with one of these scopes: full conversation, active search results, or an inclusive cursor range. This preserves the current behavior where an active range wins, otherwise the active search display is exported, otherwise the conversation is exported.
- The export sheet receives a database-derived count. On confirmation, the save panel opens and the database streams the selected messages in chronological batches to a temporary sibling file in the destination directory.
- On successful close and flush, atomically replace the destination with the temporary file. On cancellation, query failure, formatting failure, or write failure, delete the temporary file and leave the destination absent or unchanged. Users never receive a partial transcript.
- TXT and Markdown output keep the existing header, count, timestamps, date transitions, sender labels, service labels, attachment markers, reaction lines, Markdown escaping, and singular/plural wording (`MessageDatabase.swift:623-744`). Formatting state such as the last emitted date carries across batch boundaries.
- All / Sent / Received filtering applies identically to the UI page, search results, range count, full export, search export, and range export.

### Display candidates and counts

- Define one shared SQL primary-display-candidate predicate for all window, search, count, range, and export scans: `COALESCE(m.associated_message_type, 0) = 0` and at least one of `TRIM(REPLACE(COALESCE(m.text, ''), char(65532), '')) <> ''`, `m.attributedBody IS NOT NULL`, or `m.cache_has_attachments = 1`.
- The predicate is only the bounded SQL candidate set. A shared hydrator then decodes attributed bodies, resolves attachments, removes the object-replacement character, and applies the final displayability rule. Counts and exports use that same hydrator, so malformed attributed bodies and empty rows cannot create count/output mismatches.
- A fast SQL-only count is not used as the final displayed/exported count because SQLite cannot know whether an attributed-body blob decodes to displayable text. Count scans are batched and return the number of successfully hydrated displayable messages.

### Boundary behavior

- 0 messages or no selected contact: return an empty page, do not request another page, and disable export. This matches the current empty state at `MessageListView.swift:153-169`.
- 1 message: return one chronological message; a range with that message at both endpoints is inclusive and uses singular count text.
- Empty search: show the normal paged conversation. Empty or incomplete range: show the selection prompt and disable export. A message with no text, no attachment, and no displayable body remains omitted as it is today.
- Maximum case: a 100,000-plus-message synthetic conversation keeps at most five UI pages and at most one bounded search-result window in SwiftUI memory. Page size is bounded at 500, export batches use a configured fixed maximum, and equal timestamps remain fully ordered by rowid.
- Error case: invalid or unreadable SQLite input, malformed rows, cancellation, and destination write failures return a handled error or cancellation result. They never replace the active conversation with stale or partial results. Malformed attributed bodies preserve the existing text fallback.

### Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| Reaction state crosses page boundaries | Hydrate reaction rows by target GUID for each page and test reactions around page edges. |
| Equal timestamps duplicate or omit rows | Use the raw date plus rowid in every page and range predicate; test adjacent equal-date rows. |
| Prepending changes the user's scroll position | Capture a visible message anchor before insertion and restore it after the page is applied. |
| Streaming output changes formatting at batch edges | Carry date-header state across batches and compare output with the existing formatter on synthetic fixtures. |
| Search becomes a second full-memory scan | Stop each search result window at its bounded size, expose continuation, check cancellation per row, and reject stale search generations. |
| Old database results publish after a file switch | Gate publication on both the database-generation token and conversation identity. |

## Files

- `Package.swift` - update the executable package with a Swift test target.
- `Sources/MessageExtract/Models.swift` - add `MessageCursor`, page, and export-selection value types; preserve existing message domain fields while attaching the cursor.
- `Sources/MessageExtract/MessageDatabase.swift` - retain the UI-facing database facade while delegating raw SQLite work to the serialized repository; implement keyset windows, reaction-safe hydration, whole-conversation bounded search, exact filtered counts, bounded export queries, and atomic incremental TXT/Markdown writing.
- `Sources/MessageExtract/MessageRepository.swift` - create the actor-owned read-only SQLite executor, database-generation boundary, bidirectional window APIs, candidate scans, cancellation checks, and test-only query metrics.
- `Sources/MessageExtract/ContentView.swift` - replace the recent/full-history sequence with cancelable bounded-window state, database/conversation generation checks, filter-aware loading, search-result loading, and cursor-based export requests.
- `Sources/MessageExtract/MessageListView.swift` - render the bounded window, add top and bottom paging triggers, preserve scroll anchors, use cursor endpoints for ranges, and route whole-conversation search through the data layer.
- `Sources/MessageExtract/ExportOptionsSheet.swift` - accept the database-derived selection count while preserving the existing options and controls.
- `Tests/MessageExtractTests/MessageDatabaseTests.swift` - add runtime-created synthetic SQLite fixtures covering cursor ordering, page boundaries, equal timestamps, older/newer/around windows, range inclusivity, filters, search continuation and cancellation, generation rejection, primary-display candidates, reactions, bounded hydration metrics, and atomic streaming TXT/Markdown output.
- `README.md` - add concise developer documentation for cursor paging, batch export, synthetic fixtures, and verification commands.

No database file, export, screenshot, analytics, network call, telemetry, or personal data is added. FTS caching remains outside phase 1.

## Done

Run all commands from the repository root. Keep SwiftPM build artifacts outside the repository:

```sh
scratch="$(mktemp -d /tmp/message-extract-spm.XXXXXX)"
swift build --scratch-path "$scratch"
swift test --scratch-path "$scratch"
swift test --filter MessageDatabaseTests --scratch-path "$scratch"
git diff --check
```

Success means `swift build` succeeds, the complete test suite passes, the focused database suite passes, and `git diff --check` prints no diagnostics. The focused suite is the end-to-end check: it creates an anonymized SQLite fixture, pages it in both directions, searches it with bounded continuation, selects ranges, applies filters, and compares atomically streamed files with expected TXT and Markdown output. It also asserts that initial hydration never exceeds `pageSize + 1`, search results never exceed the configured result window, export batches never exceed the configured batch size, and cancellation stops a long synthetic scan without requiring a millisecond threshold.
