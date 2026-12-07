import Foundation
import SQLite3
import XCTest
@testable import MessageExtract

final class MessageDatabaseTests: XCTestCase {
    private var fixtureURL: URL!
    private var repository: MessageRepository!
    private var contact: Contact!
    private var cursors: [Int: MessageCursor] = [:]

    override func setUp() async throws {
        try await super.setUp()
        fixtureURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("message-extract-fixture-\(UUID().uuidString).db")
        try createFixture(at: fixtureURL)
        repository = MessageRepository(configuration: MessageRepositoryConfiguration(
            pageSize: 3,
            searchWindowSize: 3,
            scanBatchSize: 2,
            exportBatchSize: 2
        ))
        _ = try await repository.openDatabase(at: fixtureURL.path)
        contact = Contact(
            id: "handle:alice@example.com",
            kind: .oneOnOne(handle: "alice@example.com"),
            displayName: "Alice",
            subtitle: "alice@example.com",
            lastMessageDate: nil,
            messageCount: 0
        )

        let all = try await repository.loadMessages(
            in: MessageRange(MessageCursor(rawDate: 0, rowid: 1), MessageCursor(rawDate: 10_000, rowid: 10_000)),
            for: contact
        )
        cursors = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.cursor) })
    }

    override func tearDown() async throws {
        await repository.closeDatabase()
        try? FileManager.default.removeItem(at: fixtureURL)
        try await super.tearDown()
    }

    func testKeysetPagingEqualDatesAndAroundWindow() async throws {
        let newest = try await repository.loadNewestWindow(for: contact, pageSize: 3)
        XCTAssertEqual(newest.messages.map(\.id), [6, 7, 8])
        XCTAssertTrue(newest.hasOlder)
        XCTAssertFalse(newest.hasNewer)

        let older = try await repository.loadOlderWindow(
            for: contact,
            before: newest.messages[0].cursor,
            pageSize: 3
        )
        XCTAssertEqual(older.messages.map(\.id), [3, 4, 5])
        XCTAssertTrue(older.hasOlder)
        XCTAssertTrue(older.hasNewer)

        let around = try await repository.loadWindow(
            around: cursors[3]!,
            for: contact,
            pageSize: 5
        )
        XCTAssertEqual(around.messages.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertTrue(around.hasOlder) // The malformed row is still a SQL candidate; hydration omits it.
        XCTAssertTrue(around.hasNewer)

        let newer = try await repository.loadNewerWindow(
            for: contact,
            after: cursors[5]!,
            pageSize: 2
        )
        XCTAssertEqual(newer.messages.map(\.id), [6, 7])
        XCTAssertTrue(newer.hasNewer)

        XCTAssertEqual(newest.messages.map { $0.cursor }, newest.messages.map { $0.cursor }.sorted())
        XCTAssertEqual(cursors[1]!.rawDate, cursors[2]!.rawDate)
        XCTAssertLessThan(cursors[1]!, cursors[2]!)
    }

    func testHydratorCandidatesAttributedTextAttachmentsAndCrossPageReaction() async throws {
        let all = try await repository.loadMessages(
            in: MessageRange(MessageCursor(rawDate: 0, rowid: 1), MessageCursor(rawDate: 10_000, rowid: 10_000)),
            for: contact
        )
        XCTAssertEqual(all.map(\.id), [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(all.first(where: { $0.id == 5 })?.text, "attributed hit")
        XCTAssertEqual(all.first(where: { $0.id == 4 })?.attachments.count, 1)
        XCTAssertEqual(all.first(where: { $0.id == 4 })?.text, "")

        let reaction = all.first(where: { $0.id == 3 })?.reactions.first
        XCTAssertEqual(reaction?.kind, .like)
        XCTAssertEqual(reaction?.isFromMe, false)
        XCTAssertNil(reaction?.senderName)
        XCTAssertNil(all.first(where: { $0.id == 9 }))
    }

    func testFilteredCountRangeAndSearchContinuation() async throws {
        let allCount = try await repository.countMessages(for: contact, filter: .all)
        let sentCount = try await repository.countMessages(for: contact, filter: .sent)
        let receivedCount = try await repository.countMessages(for: contact, filter: .received)
        XCTAssertEqual(allCount, 8)
        XCTAssertEqual(sentCount, 4)
        XCTAssertEqual(receivedCount, 4)

        let range = MessageRange(cursors[5]!, cursors[2]!)
        XCTAssertEqual(range.lowerBound, cursors[2]!)
        let rangeCount = try await repository.count(
            for: contact,
            filter: .all,
            searchQuery: nil,
            range: range
        )
        let sentRangeCount = try await repository.count(
            for: contact,
            filter: .sent,
            searchQuery: nil,
            range: range
        )
        XCTAssertEqual(rangeCount, 4)
        XCTAssertEqual(sentRangeCount, 2)

        let first = try await repository.search(for: contact, query: "search", limit: 2)
        XCTAssertEqual(first.messages.map(\.id), [6, 7])
        XCTAssertEqual(first.messages.count, 2)
        XCTAssertTrue(first.hasMore)
        let second = try await repository.search(
            for: contact,
            query: "search",
            after: first.continuationCursor,
            limit: 2
        )
        XCTAssertEqual(second.messages.map(\.id), [8])
        XCTAssertFalse(second.hasMore)

        let attributed = try await repository.search(for: contact, query: "ATTRIBUTED")
        XCTAssertEqual(attributed.messages.map(\.id), [5])

        let sent = try await repository.search(for: contact, query: "search", filter: .sent)
        XCTAssertEqual(sent.messages.map(\.id), [6, 8])
    }

    func testBoundedMetricsAtomicStreamingAndGenerationRejection() async throws {
        await repository.resetMetrics()
        let newest = try await repository.loadNewestWindow(for: contact, pageSize: 3)
        XCTAssertEqual(newest.messages.count, 3)
        var metrics = await repository.currentMetrics
        XCTAssertLessThanOrEqual(metrics.maxPrimaryRowsHydrated, 4)

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("message-export-\(UUID().uuidString).txt")
        let options = ExportOptions()
        let selection = ExportSelection(filter: .all, scope: .fullConversation)
        let result = try await repository.export(
            selection: selection,
            for: contact,
            options: options,
            to: destination
        )
        XCTAssertEqual(result.messageCount, 8)
        let streamed = try String(contentsOf: destination, encoding: .utf8)
        let expectedMessages = try await repository.loadMessages(
            in: MessageRange(cursors[1]!, cursors[8]!),
            for: contact
        )
        XCTAssertEqual(streamed, MessageExportFormatter.format(
            contact: contact,
            messages: expectedMessages,
            options: options
        ))

        let markdownDestination = FileManager.default.temporaryDirectory
            .appendingPathComponent("message-export-\(UUID().uuidString).md")
        var markdownOptions = options
        markdownOptions.format = .md
        let markdownResult = try await repository.export(
            selection: selection,
            for: contact,
            options: markdownOptions,
            to: markdownDestination
        )
        XCTAssertEqual(markdownResult.messageCount, 8)
        let markdown = try String(contentsOf: markdownDestination, encoding: .utf8)
        XCTAssertEqual(markdown, MessageExportFormatter.format(
            contact: contact,
            messages: expectedMessages,
            options: markdownOptions
        ))

        metrics = await repository.currentMetrics
        XCTAssertLessThanOrEqual(metrics.maxExportBatch, 2)
        XCTAssertLessThanOrEqual(metrics.maxSearchResults, 3)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.removeItem(at: markdownDestination)

        let generation = await repository.generation
        do {
            _ = try await repository.loadNewestWindow(
            for: contact,
            expectedGeneration: generation &+ 1
            )
            XCTFail("A stale generation unexpectedly loaded")
        } catch {
            XCTAssertEqual(error as? MessageRepositoryError, .staleGeneration)
        }
    }

    func testCancellationDoesNotPublishOrLeaveAnExport() async throws {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("cancelled-export-\(UUID().uuidString).txt")
        let task = Task {
            try await repository.export(
                selection: ExportSelection(filter: .all, scope: .fullConversation),
                for: contact,
                options: ExportOptions(),
                to: destination
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled export unexpectedly completed")
        } catch is CancellationError {
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testCancellationStopsALongKeysetScan() async throws {
        let largeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("message-extract-large-fixture-\(UUID().uuidString).db")
        try createLargeFixture(at: largeURL)
        let largeRepository = MessageRepository(configuration: MessageRepositoryConfiguration(
            pageSize: 3,
            scanBatchSize: 1,
            exportBatchSize: 2
        ))
        _ = try await largeRepository.openDatabase(at: largeURL.path)
        let task = Task {
            try await largeRepository.countMessages(for: contact, filter: .all)
        }
        await Task.yield()
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("The long scan was not cancelled")
        } catch is CancellationError {
            let metrics = await largeRepository.currentMetrics
            XCTAssertLessThan(metrics.steppedRows, 5_000)
        }
        await largeRepository.closeDatabase()
        try? FileManager.default.removeItem(at: largeURL)
    }

    func testGroupConversationResolvesSendersAndReactions() async throws {
        let groups = try await repository.loadContacts()
        let group = try XCTUnwrap(groups.first(where: { $0.id == "chat:2" }))
        let window = try await repository.loadNewestWindow(for: group, pageSize: 10)
        let message = try XCTUnwrap(window.messages.first)
        XCTAssertEqual(message.text, "group hello")
        XCTAssertEqual(message.senderName, "bob@example.com")
        XCTAssertEqual(message.reactions.first?.senderName, "bob@example.com")
    }

    func testRemoveAllCopiesDeletesOnlyAppCopies() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("copies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        MessageRepository.removeAllCopies(in: dir) // empty directory: no-op
        MessageRepository.removeAllCopies(in: dir.appendingPathComponent("missing"))
        for name in ["MessageExtract-a.db", "MessageExtract-a.db-wal", "MessageExtract-a.db-shm", "other.db"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        MessageRepository.removeAllCopies(in: dir)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(left, ["other.db"])
    }

    func testEmptyAndInvalidInputsAreHandled() async throws {
        let unknown = Contact(
            id: "handle:unknown@example.com",
            kind: .oneOnOne(handle: "unknown@example.com"),
            displayName: "Unknown",
            subtitle: "",
            lastMessageDate: nil,
            messageCount: 0
        )
        let emptyWindow = try await repository.loadNewestWindow(for: unknown)
        XCTAssertTrue(emptyWindow.messages.isEmpty)
        XCTAssertFalse(emptyWindow.hasOlder)
        XCTAssertFalse(emptyWindow.hasNewer)
        let emptyCount = try await repository.countMessages(for: unknown)
        XCTAssertEqual(emptyCount, 0)
        let emptySearch = try await repository.search(for: contact, query: "")
        XCTAssertTrue(emptySearch.messages.isEmpty)
        XCTAssertFalse(emptySearch.hasMore)

        let invalidURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-a-sqlite-\(UUID().uuidString).db")
        try Data("not sqlite".utf8).write(to: invalidURL)
        let invalidRepository = MessageRepository()
        do {
            _ = try await invalidRepository.openDatabase(at: invalidURL.path)
            XCTFail("Invalid SQLite input unexpectedly opened")
        } catch let error as MessageRepositoryError {
            guard case .databaseOpenFailed = error else {
                return XCTFail("Unexpected repository error: \(error)")
            }
        }
        try? FileManager.default.removeItem(at: invalidURL)
    }

    private func createFixture(at url: URL) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
            CREATE TABLE handle (rowid INTEGER PRIMARY KEY, id TEXT NOT NULL);
            CREATE TABLE chat (rowid INTEGER PRIMARY KEY, display_name TEXT);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            CREATE TABLE message (
                rowid INTEGER PRIMARY KEY,
                date INTEGER,
                text TEXT,
                attributedBody BLOB,
                is_from_me INTEGER,
                service TEXT,
                cache_has_attachments INTEGER,
                handle_id INTEGER,
                guid TEXT,
                associated_message_guid TEXT,
                associated_message_type INTEGER
            );
            CREATE TABLE attachment (rowid INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, transfer_name TEXT);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            INSERT INTO handle(rowid, id) VALUES (1, 'alice@example.com');
            INSERT INTO handle(rowid, id) VALUES (2, 'bob@example.com');
            INSERT INTO chat(rowid, display_name) VALUES (1, 'Alice');
            INSERT INTO chat(rowid, display_name) VALUES (2, 'Friends');
            INSERT INTO chat_handle_join(chat_id, handle_id) VALUES (1, 1);
            INSERT INTO chat_handle_join(chat_id, handle_id) VALUES (2, 1);
            INSERT INTO chat_handle_join(chat_id, handle_id) VALUES (2, 2);
            """
        try execSQL(schema, db: db)

        let attributed = attributedBody("attributed hit")
        let rows: [(Int, Int, String?, Data?, Int, Int, String, Int, String?, String?, Int)] = [
            (1, 100, "old", nil, 0, 0, "iMessage", 0, "g1", nil, 0),
            (2, 100, "same timestamp", nil, 1, 1, "iMessage", 0, "g2", nil, 0),
            (3, 200, "middle", nil, 0, 0, "iMessage", 0, "g3", nil, 0),
            (4, 300, "\u{FFFC}", nil, 1, 1, "SMS", 1, "g4", nil, 0),
            (5, 400, nil, attributed, 0, 0, "iMessage", 0, "g5", nil, 0),
            (6, 500, "search me", nil, 1, 1, "iMessage", 0, "g6", nil, 0),
            (7, 600, "search too", nil, 0, 0, "iMessage", 0, "g7", nil, 0),
            (8, 700, "search last", nil, 1, 1, "RCS", 0, "g8", nil, 0),
            (9, 50, nil, Data([0x01, 0x02, 0x03]), 0, 0, "iMessage", 0, "g9", nil, 0)
        ]
        for row in rows {
            let id = row.0
            let text = row.2.map(sqlString) ?? "NULL"
            let body = row.3.map { "X'\($0.map { String(format: "%02x", $0) }.joined())'" } ?? "NULL"
            let sql = "INSERT INTO message(rowid,date,text,attributedBody,is_from_me,service,cache_has_attachments,handle_id,guid,associated_message_guid,associated_message_type) VALUES (\(id),\(row.1),\(text),\(body),\(row.4),'\(row.6)',\(row.7),1,'\(row.8 ?? "")',NULL,\(row.10));"
            try execSQL(sql, db: db)
            try execSQL("INSERT INTO chat_message_join(chat_id,message_id) VALUES (1,\(id));", db: db)
        }
        try execSQL("INSERT INTO attachment(rowid,filename,mime_type,transfer_name) VALUES (1,'~/photo.jpg','image/jpeg','photo.jpg');", db: db)
        try execSQL("INSERT INTO message_attachment_join(message_id,attachment_id) VALUES (4,1);", db: db)

        try execSQL("INSERT INTO message(rowid,date,text,is_from_me,service,cache_has_attachments,handle_id,guid,associated_message_guid,associated_message_type) VALUES (11,900,'group hello',0,'iMessage',0,2,'g11',NULL,0);", db: db)
        try execSQL("INSERT INTO chat_message_join(chat_id,message_id) VALUES (2,11);", db: db)
        try execSQL("INSERT INTO message(rowid,date,text,is_from_me,service,cache_has_attachments,handle_id,guid,associated_message_guid,associated_message_type) VALUES (12,901,NULL,0,'iMessage',0,2,'reaction-2','g11',2000);", db: db)
        try execSQL("INSERT INTO chat_message_join(chat_id,message_id) VALUES (2,12);", db: db)

        // This reaction sorts after its target and is intentionally not part
        // of the target's visible page in the newest-window test.
        try execSQL("INSERT INTO message(rowid,date,text,is_from_me,service,cache_has_attachments,handle_id,guid,associated_message_guid,associated_message_type) VALUES (10,800,NULL,0,'iMessage',0,1,'reaction-1','g3',2001);", db: db)
        try execSQL("INSERT INTO chat_message_join(chat_id,message_id) VALUES (1,10);", db: db)
    }

    private func createLargeFixture(at url: URL) throws {
        try createFixture(at: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var inserts = "BEGIN;"
        for id in 1_000...5_999 {
            inserts += "INSERT INTO message(rowid,date,text,is_from_me,service,cache_has_attachments,handle_id,guid,associated_message_guid,associated_message_type) VALUES (\(id),\(id),'long scan \(id)',0,'iMessage',0,1,'large-\(id)',NULL,0);"
            inserts += "INSERT INTO chat_message_join(chat_id,message_id) VALUES (1,\(id));"
        }
        inserts += "COMMIT;"
        try execSQL(inserts, db: db)
    }

    private func attributedBody(_ text: String) -> Data {
        var data = Data("prefix NSString class +".utf8)
        data.append(UInt8(text.utf8.count))
        data.append(contentsOf: text.utf8)
        return data
    }

    private func sqlString(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func execSQL(_ sql: String, db: OpaquePointer?) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(message)
            throw NSError(domain: "MessageDatabaseTests", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
        }
    }
}
