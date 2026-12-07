import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum MessageRepositoryError: Error, LocalizedError, Sendable, Equatable {
    case noDatabase
    case databaseCopyFailed(String)
    case databaseOpenFailed(String)
    case queryFailed(String)
    case writeFailed(String)
    case staleGeneration

    var errorDescription: String? {
        switch self {
        case .noDatabase:
            return "No message database is connected."
        case .databaseCopyFailed(let message):
            return "Could not copy the message database: \(message)"
        case .databaseOpenFailed(let message):
            return "Could not open the message database: \(message)"
        case .queryFailed(let message):
            return "Could not read the message database: \(message)"
        case .writeFailed(let message):
            return "Could not write the export: \(message)"
        case .staleGeneration:
            return "The message database changed while the operation was running."
        }
    }
}

struct MessageRepositoryConfiguration: Sendable {
    let pageSize: Int
    let searchWindowSize: Int
    let scanBatchSize: Int
    let exportBatchSize: Int

    init(
        pageSize: Int = 400,
        searchWindowSize: Int = 200,
        scanBatchSize: Int = 400,
        exportBatchSize: Int = 400
    ) {
        self.pageSize = min(max(1, pageSize), 500)
        self.searchWindowSize = min(max(1, searchWindowSize), 200)
        self.scanBatchSize = min(max(1, scanBatchSize), 500)
        self.exportBatchSize = min(max(1, exportBatchSize), 500)
    }
}

struct MessageRepositoryMetrics: Sendable, Equatable {
    var maxPrimaryRowsHydrated = 0
    var maxHydrationBatch = 0
    var maxSearchResults = 0
    var maxExportBatch = 0
    var steppedRows = 0
}

struct MessageExportResult: Sendable {
    let messageCount: Int
    let destination: URL
}

/// Serialized, read-only owner of the copied Messages database.
///
/// No other type receives the connection pointer. The actor also provides the
/// generation boundary used to invalidate work when a different database is
/// selected.
actor MessageRepository {
    let configuration: MessageRepositoryConfiguration
    private let resolver: ContactResolver
    private var db: OpaquePointer?
    private var copiedDatabasePath: String?
    private(set) var databasePath: String?
    private(set) var generation: UInt64 = 0
    private var metrics = MessageRepositoryMetrics()

    init(
        configuration: MessageRepositoryConfiguration = MessageRepositoryConfiguration(),
        resolver: ContactResolver = ContactResolver()
    ) {
        self.configuration = configuration
        self.resolver = resolver
    }

    var currentMetrics: MessageRepositoryMetrics { metrics }

    func resetMetrics() {
        metrics = MessageRepositoryMetrics()
    }

    static func canReallyRead(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { if let db { sqlite3_close(db) } }
        guard openResult == SQLITE_OK, db != nil else { return false }

        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(
            db,
            "SELECT name FROM sqlite_master LIMIT 1",
            -1,
            &statement,
            nil
        )
        defer { sqlite3_finalize(statement) }
        guard prepareResult == SQLITE_OK else { return false }
        let stepResult = sqlite3_step(statement)
        return stepResult == SQLITE_ROW || stepResult == SQLITE_DONE
    }

    /// Copies the database and its WAL/SHM sidecars before opening a fresh
    /// read-only connection. A new generation is created for every selection,
    /// including a selection that ultimately fails to open.
    @discardableResult
    func openDatabase(at path: String) throws -> UInt64 {
        generation &+= 1
        closeDatabase()
        databasePath = nil

        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.copyNamePrefix)\(UUID().uuidString).db")
        let temporaryPath = temporaryURL.path

        do {
            try FileManager.default.copyItem(atPath: path, toPath: temporaryPath)
            for suffix in ["-wal", "-shm"] {
                let sidecar = path + suffix
                if FileManager.default.fileExists(atPath: sidecar) {
                    try FileManager.default.copyItem(atPath: sidecar, toPath: temporaryPath + suffix)
                }
            }
        } catch {
            Self.removeCopiedDatabase(at: temporaryPath)
            throw MessageRepositoryError.databaseCopyFailed(error.localizedDescription)
        }

        var opened: OpaquePointer?
        let result = sqlite3_open_v2(temporaryPath, &opened, SQLITE_OPEN_READONLY, nil)
        guard result == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite open failed"
            if let opened { sqlite3_close(opened) }
            Self.removeCopiedDatabase(at: temporaryPath)
            throw MessageRepositoryError.databaseOpenFailed(message)
        }
        guard Self.isReadableSQLiteDatabase(opened) else {
            let message = String(cString: sqlite3_errmsg(opened))
            sqlite3_close(opened)
            Self.removeCopiedDatabase(at: temporaryPath)
            throw MessageRepositoryError.databaseOpenFailed(message)
        }

        db = opened
        copiedDatabasePath = temporaryPath
        databasePath = path
        return generation
    }

    func closeDatabase() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        if let copiedDatabasePath {
            Self.removeCopiedDatabase(at: copiedDatabasePath)
            self.copiedDatabasePath = nil
        }
    }

    func requestContactsAccess() async -> (Bool, Int) {
        let resolver = self.resolver
        return await withCheckedContinuation { continuation in
            resolver.requestAccess { granted in
                continuation.resume(returning: (granted, resolver.uniqueContactCount))
            }
        }
    }

    func loadContacts() throws -> [Contact] {
        guard db != nil else { throw MessageRepositoryError.noDatabase }
        var results = loadOneOnOneContacts()
        results.append(contentsOf: loadGroupContacts())
        results.sort { ($0.lastMessageDate ?? .distantPast) > ($1.lastMessageDate ?? .distantPast) }
        return results
    }

    func loadNewestWindow(
        for contact: Contact,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        let size = normalizedPageSize(pageSize)
        let rows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: nil,
            after: nil,
            range: nil,
            exact: nil,
            order: .descending,
            limit: size + 1
        )
        let hasOlder = rows.count > size
        let messages = try hydrate(Array(rows.prefix(size)), contact: contact, includeReactions: true)
            .reversed()
        try validate(context)
        return makeWindow(Array(messages), hasOlder: hasOlder, hasNewer: false)
    }

    func loadOlderWindow(
        for contact: Contact,
        before cursor: MessageCursor,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        let size = normalizedPageSize(pageSize)
        let rows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: cursor,
            after: nil,
            range: nil,
            exact: nil,
            order: .descending,
            limit: size + 1
        )
        let hasOlder = rows.count > size
        let messages = try hydrate(Array(rows.prefix(size)), contact: contact, includeReactions: true)
            .reversed()
        try validate(context)
        return makeWindow(Array(messages), hasOlder: hasOlder, hasNewer: true)
    }

    func loadNewerWindow(
        for contact: Contact,
        after cursor: MessageCursor,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        let size = normalizedPageSize(pageSize)
        let rows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: nil,
            after: cursor,
            range: nil,
            exact: nil,
            order: .ascending,
            limit: size + 1
        )
        let hasNewer = rows.count > size
        let messages = try hydrate(Array(rows.prefix(size)), contact: contact, includeReactions: true)
        try validate(context)
        return makeWindow(messages, hasOlder: true, hasNewer: hasNewer)
    }

    func loadWindow(
        around cursor: MessageCursor,
        for contact: Contact,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        let size = normalizedPageSize(pageSize)
        let leftSize = size / 2
        let rightSize = size - leftSize - 1

        let olderRows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: cursor,
            after: nil,
            range: nil,
            exact: nil,
            order: .descending,
            limit: max(1, leftSize + 1)
        )
        let newerRows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: nil,
            after: cursor,
            range: nil,
            exact: nil,
            order: .ascending,
            limit: max(1, rightSize + 1)
        )
        let targetRows = try queryPrimary(
            contact: contact,
            filter: filter,
            before: nil,
            after: nil,
            range: nil,
            exact: cursor,
            order: .ascending,
            limit: 1
        )

        let selectedOlder = Array(olderRows.prefix(leftSize)).reversed()
        let selectedNewer = Array(newerRows.prefix(rightSize))
        let rows = Array(selectedOlder) + targetRows + selectedNewer
        let messages = try hydrate(rows, contact: contact, includeReactions: true)
        try validate(context)
        return makeWindow(
            messages,
            hasOlder: olderRows.count > leftSize,
            hasNewer: newerRows.count > rightSize
        )
    }

    // Alternate argument order keeps the operation convenient at call sites
    // that read exactly like the paging contract.
    func loadOlderWindow(
        before cursor: MessageCursor,
        for contact: Contact,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        try await loadOlderWindow(
            for: contact,
            before: cursor,
            filter: filter,
            pageSize: pageSize,
            expectedGeneration: expectedGeneration
        )
    }

    func loadNewerWindow(
        after cursor: MessageCursor,
        for contact: Contact,
        filter: DirectionFilter = .all,
        pageSize: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageWindow {
        try await loadNewerWindow(
            for: contact,
            after: cursor,
            filter: filter,
            pageSize: pageSize,
            expectedGeneration: expectedGeneration
        )
    }

    func search(
        for contact: Contact,
        query: String,
        after cursor: MessageCursor? = nil,
        filter: DirectionFilter = .all,
        limit: Int? = nil,
        expectedGeneration: UInt64? = nil
    ) async throws -> SearchWindow {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        guard !query.isEmpty else { return .empty }
        let resultLimit = min(max(1, limit ?? configuration.searchWindowSize), 200)
        var scanCursor = cursor
        var matches: [ChatMessage] = []
        var lastReturnedCursor: MessageCursor?
        var hasMore = false

        while true {
            try Task.checkCancellation()
            let rows = try queryPrimary(
                contact: contact,
                filter: filter,
                before: nil,
                after: scanCursor,
                range: nil,
                exact: nil,
                order: .ascending,
                limit: configuration.scanBatchSize
            )
            guard !rows.isEmpty else { break }

            let hydrated = try hydrate(rows, contact: contact, includeReactions: true)
            try Task.checkCancellation()
            metrics.maxSearchResults = max(metrics.maxSearchResults, matches.count)
            for message in hydrated {
                try Task.checkCancellation()
                scanCursor = message.cursor
                if message.text.localizedCaseInsensitiveContains(query) {
                    if matches.count < resultLimit {
                        matches.append(message)
                        lastReturnedCursor = message.cursor
                    } else {
                        hasMore = true
                        break
                    }
                }
            }
            if hasMore { break }

            // A malformed/empty candidate can be omitted by the hydrator, so
            // advance using the raw SQL cursor as well as the hydrated rows.
            scanCursor = rows.last?.cursor ?? scanCursor
            if rows.count < configuration.scanBatchSize { break }
            try validate(context)
            await Task.yield()
        }

        try validate(context)
        metrics.maxSearchResults = max(metrics.maxSearchResults, matches.count)
        return SearchWindow(
            messages: matches,
            continuationCursor: hasMore ? lastReturnedCursor : nil,
            hasMore: hasMore
        )
    }

    func countMessages(
        for contact: Contact,
        filter: DirectionFilter = .all,
        expectedGeneration: UInt64? = nil
    ) async throws -> Int {
        try await count(
            for: contact,
            filter: filter,
            searchQuery: nil,
            range: nil,
            expectedGeneration: expectedGeneration
        )
    }

    func count(
        for contact: Contact,
        filter: DirectionFilter = .all,
        searchQuery: String?,
        range: MessageRange?,
        expectedGeneration: UInt64? = nil
    ) async throws -> Int {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        var result = 0
        try await streamSelectedMessages(
            contact: contact,
            filter: filter,
            searchQuery: searchQuery,
            range: range,
            includeReactions: false,
            context: context,
            batchSize: configuration.scanBatchSize
        ) { batch in
            result += batch.count
        }
        return result
    }

    func count(
        for contact: Contact,
        selection: ExportSelection,
        expectedGeneration: UInt64? = nil
    ) async throws -> Int {
        let parts = selectionParts(selection.scope)
        return try await count(
            for: contact,
            filter: selection.filter,
            searchQuery: parts.searchQuery,
            range: parts.range,
            expectedGeneration: expectedGeneration
        )
    }

    func loadMessages(
        in range: MessageRange,
        for contact: Contact,
        filter: DirectionFilter = .all,
        expectedGeneration: UInt64? = nil
    ) async throws -> [ChatMessage] {
        let context = try makeContext(contact: contact, filter: filter, expectedGeneration: expectedGeneration)
        var result: [ChatMessage] = []
        try await streamSelectedMessages(
            contact: contact,
            filter: filter,
            searchQuery: nil,
            range: range,
            includeReactions: true,
            context: context,
            batchSize: configuration.scanBatchSize
        ) { batch in
            result.append(contentsOf: batch)
        }
        return result
    }

    /// Streams an export into a sibling temporary file and replaces the
    /// destination only after the complete file has flushed successfully.
    func export(
        selection: ExportSelection,
        for contact: Contact,
        options: ExportOptions,
        to destination: URL,
        expectedGeneration: UInt64? = nil
    ) async throws -> MessageExportResult {
        let context = try makeContext(contact: contact, filter: selection.filter, expectedGeneration: expectedGeneration)
        let parts = selectionParts(selection.scope)
        let messageCount = try await count(
            for: contact,
            filter: selection.filter,
            searchQuery: parts.searchQuery,
            range: parts.range,
            expectedGeneration: context.generation
        )
        try validate(context)

        let temporaryURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fileManager = FileManager.default
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw MessageRepositoryError.writeFailed("Could not create a temporary export file.")
        }

        var fileHandle: FileHandle?
        do {
            fileHandle = try FileHandle(forWritingTo: temporaryURL)
            guard let handle = fileHandle else { throw MessageRepositoryError.writeFailed("Could not open the temporary export file.") }
            let writer = IncrementalExportWriter(contact: contact, options: options, messageCount: messageCount)
            try writer.writeHeader(to: handle)
            try await streamSelectedMessages(
                contact: contact,
                filter: selection.filter,
                searchQuery: parts.searchQuery,
                range: parts.range,
                includeReactions: true,
                context: context,
                batchSize: configuration.exportBatchSize
            ) { batch in
                metrics.maxExportBatch = max(metrics.maxExportBatch, batch.count)
                try writer.write(batch, to: handle)
            }
            try Task.checkCancellation()
            try handle.synchronize()
            try handle.close()
            fileHandle = nil
            try replaceDestination(temporaryURL, destination: destination)
            return MessageExportResult(messageCount: messageCount, destination: destination)
        } catch {
            try? fileHandle?.close()
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    private struct QueryContext {
        let generation: UInt64
        let contactID: String
        let filter: DirectionFilter
    }

    private enum QueryOrder {
        case ascending
        case descending

        var sql: String {
            switch self {
            case .ascending: return "ASC"
            case .descending: return "DESC"
            }
        }
    }

    private struct RawMessageRow {
        let rowid: Int64
        let rawDate: Int64
        let text: String
        let attributedBody: Data?
        let isFromMe: Bool
        let service: String
        let hasAttachments: Bool
        let senderName: String?
        let guid: String?

        var cursor: MessageCursor { MessageCursor(rawDate: rawDate, rowid: rowid) }
    }

    private struct RawReactionRow {
        let rawDate: Int64
        let rowid: Int64
        let isFromMe: Bool
        let senderName: String?
        let associatedGUID: String
        let type: Int

        var cursor: MessageCursor { MessageCursor(rawDate: rawDate, rowid: rowid) }
    }

    private func normalizedPageSize(_ requested: Int?) -> Int {
        min(max(1, requested ?? configuration.pageSize), 500)
    }

    private func makeContext(
        contact: Contact,
        filter: DirectionFilter,
        expectedGeneration: UInt64?
    ) throws -> QueryContext {
        guard db != nil else { throw MessageRepositoryError.noDatabase }
        if let expectedGeneration, expectedGeneration != generation {
            throw MessageRepositoryError.staleGeneration
        }
        return QueryContext(generation: generation, contactID: contact.id, filter: filter)
    }

    private func validate(_ context: QueryContext) throws {
        try Task.checkCancellation()
        guard db != nil, context.generation == generation else {
            throw MessageRepositoryError.staleGeneration
        }
    }

    private func makeWindow(_ messages: [ChatMessage], hasOlder: Bool, hasNewer: Bool) -> MessageWindow {
        MessageWindow(
            messages: messages,
            oldestCursor: messages.first?.cursor,
            newestCursor: messages.last?.cursor,
            hasOlder: hasOlder && !messages.isEmpty,
            hasNewer: hasNewer && !messages.isEmpty
        )
    }

    private func queryPrimary(
        contact: Contact,
        filter: DirectionFilter,
        before: MessageCursor?,
        after: MessageCursor?,
        range: MessageRange?,
        exact: MessageCursor?,
        order: QueryOrder,
        limit: Int
    ) throws -> [RawMessageRow] {
        guard let db else { throw MessageRepositoryError.noDatabase }
        let includeSender: Bool
        let conversationSQL: String
        switch contact.kind {
        case .oneOnOne:
            includeSender = false
            conversationSQL = """
                m.rowid IN (
                    SELECT cmj.message_id
                    FROM chat_message_join cmj
                    JOIN chat_handle_join chj ON cmj.chat_id = chj.chat_id
                    JOIN handle h ON chj.handle_id = h.rowid
                    WHERE h.id = ?
                      AND chj.chat_id IN (
                          SELECT chat_id FROM chat_handle_join
                          GROUP BY chat_id HAVING COUNT(handle_id) = 1
                      )
                )
                """
        case .group:
            includeSender = true
            conversationSQL = """
                EXISTS (
                    SELECT 1 FROM chat_message_join cmj
                    WHERE cmj.chat_id = ? AND cmj.message_id = m.rowid
                )
                """
        }

        var predicates = [
            conversationSQL,
            "COALESCE(m.associated_message_type, 0) = 0",
            "(TRIM(REPLACE(COALESCE(m.text, ''), char(65532), '')) <> '' OR m.attributedBody IS NOT NULL OR m.cache_has_attachments = 1)"
        ]
        switch filter {
        case .all: break
        case .sent: predicates.append("m.is_from_me = 1")
        case .received: predicates.append("m.is_from_me = 0")
        }
        if before != nil {
            predicates.append("(m.date, m.rowid) < (?, ?)")
        }
        if after != nil {
            predicates.append("(m.date, m.rowid) > (?, ?)")
        }
        if range != nil {
            predicates.append("(m.date, m.rowid) >= (?, ?)")
            predicates.append("(m.date, m.rowid) <= (?, ?)")
        }
        if exact != nil {
            predicates.append("m.date = ? AND m.rowid = ?")
        }

        let senderColumn = includeSender ? "h.id" : "NULL"
        let join = includeSender ? "LEFT JOIN handle h ON m.handle_id = h.rowid" : ""
        let sql = """
            SELECT m.rowid, m.date, m.text, m.attributedBody, m.is_from_me,
                   COALESCE(m.service, 'iMessage'), m.cache_has_attachments,
                   \(senderColumn), m.guid
            FROM message m
            \(join)
            WHERE \(predicates.joined(separator: " AND "))
            ORDER BY m.date \(order.sql), m.rowid \(order.sql)
            LIMIT ?
            """

        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepareResult == SQLITE_OK else { throw queryError(db, sql) }
        defer { sqlite3_finalize(statement) }

        var index: Int32 = 1
        switch contact.kind {
        case .oneOnOne(let handle):
            bindText(statement, index: index, value: handle)
            index += 1
        case .group(let chatRowID):
            sqlite3_bind_int64(statement, index, chatRowID)
            index += 1
        }
        if let before {
            bindTuple(statement, index: &index, cursor: before)
        }
        if let after {
            bindTuple(statement, index: &index, cursor: after)
        }
        if let range {
            bindTuple(statement, index: &index, cursor: range.lowerBound)
            bindTuple(statement, index: &index, cursor: range.upperBound)
        }
        if let exact {
            sqlite3_bind_int64(statement, index, exact.rawDate)
            index += 1
            sqlite3_bind_int64(statement, index, exact.rowid)
            index += 1
        }
        sqlite3_bind_int(statement, index, Int32(limit))

        var rows: [RawMessageRow] = []
        while true {
            try Task.checkCancellation()
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw queryError(db, sql) }
            metrics.steppedRows += 1

            let attributedBody = blobData(statement, column: 3)
            let sender: String?
            if includeSender && sqlite3_column_type(statement, 7) != SQLITE_NULL {
                let rawSender = stringValue(statement, column: 7) ?? ""
                sender = rawSender.isEmpty ? nil : (resolver.displayName(for: rawSender) ?? rawSender)
            } else {
                sender = nil
            }
            rows.append(RawMessageRow(
                rowid: sqlite3_column_int64(statement, 0),
                rawDate: sqlite3_column_int64(statement, 1),
                text: stringValue(statement, column: 2) ?? "",
                attributedBody: attributedBody,
                isFromMe: sqlite3_column_int(statement, 4) == 1,
                service: stringValue(statement, column: 5) ?? "iMessage",
                hasAttachments: sqlite3_column_int(statement, 6) == 1,
                senderName: sender,
                guid: stringValue(statement, column: 8)
            ))
        }
        metrics.maxPrimaryRowsHydrated = max(metrics.maxPrimaryRowsHydrated, rows.count)
        return rows
    }

    private func hydrate(
        _ rows: [RawMessageRow],
        contact: Contact,
        includeReactions: Bool
    ) throws -> [ChatMessage] {
        try Task.checkCancellation()
        metrics.maxHydrationBatch = max(metrics.maxHydrationBatch, rows.count)
        let attachmentIDs = rows.compactMap { $0.hasAttachments ? $0.rowid : nil }
        let attachmentMap = try loadAttachments(forMessageIDs: attachmentIDs)
        let reactionsByTarget = includeReactions ? try loadReactions(for: rows, contact: contact) : [:]

        var messages: [ChatMessage] = []
        messages.reserveCapacity(rows.count)
        for row in rows {
            try Task.checkCancellation()
            var text = row.text
            if text.isEmpty, let attributedBody = row.attributedBody,
               let extracted = MessageDatabase.extractAttributedBodyText(attributedBody) {
                text = extracted
            }
            let attachments = attachmentMap[row.rowid] ?? []
            let cleanedText = text
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedText.isEmpty || !attachments.isEmpty else { continue }

            let reactions: [MessageReaction]
            if let guid = row.guid, let bucket = reactionsByTarget[guid] {
                reactions = bucket.values.sorted { lhs, rhs in
                    if lhs.isFromMe != rhs.isFromMe { return !lhs.isFromMe }
                    return (lhs.senderName ?? "") < (rhs.senderName ?? "")
                }
            } else {
                reactions = []
            }
            messages.append(ChatMessage(
                id: Int(row.rowid),
                text: cleanedText,
                date: Self.convertDate(row.rawDate),
                isFromMe: row.isFromMe,
                service: row.service,
                senderName: row.senderName,
                reactions: reactions,
                attachments: attachments,
                cursor: row.cursor
            ))
        }
        return messages
    }

    private func loadAttachments(forMessageIDs ids: [Int64]) throws -> [Int64: [MessageAttachment]] {
        guard !ids.isEmpty else { return [:] }
        guard let db else { throw MessageRepositoryError.noDatabase }
        var map: [Int64: [MessageAttachment]] = [:]

        for chunk in ids.chunked(maxCount: 450) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
                SELECT maj.message_id, a.filename, a.mime_type, a.transfer_name
                FROM message_attachment_join maj
                JOIN attachment a ON maj.attachment_id = a.rowid
                WHERE maj.message_id IN (\(placeholders))
                ORDER BY maj.message_id, a.rowid
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                throw queryError(db, sql)
            }
            defer { sqlite3_finalize(statement) }
            for (offset, id) in chunk.enumerated() {
                sqlite3_bind_int64(statement, Int32(offset + 1), id)
            }
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw queryError(db, sql) }
                let messageID = sqlite3_column_int64(statement, 0)
                guard let rawPath = stringValue(statement, column: 1) else { continue }
                map[messageID, default: []].append(MessageAttachment(
                    path: (rawPath as NSString).expandingTildeInPath,
                    mimeType: stringValue(statement, column: 2),
                    transferName: stringValue(statement, column: 3)
                ))
            }
        }
        return map
    }

    private func loadReactions(
        for rows: [RawMessageRow],
        contact: Contact
    ) throws -> [String: [String: MessageReaction]] {
        let targetGUIDs = Array(Set(rows.compactMap(\.guid)))
        guard !targetGUIDs.isEmpty else { return [:] }
        guard let db else { throw MessageRepositoryError.noDatabase }
        var allRows: [RawReactionRow] = []

        let conversationSQL: String
        switch contact.kind {
        case .oneOnOne:
            conversationSQL = """
                m.rowid IN (
                    SELECT cmj.message_id
                    FROM chat_message_join cmj
                    JOIN chat_handle_join chj ON cmj.chat_id = chj.chat_id
                    JOIN handle h ON chj.handle_id = h.rowid
                    WHERE h.id = ?
                      AND chj.chat_id IN (
                          SELECT chat_id FROM chat_handle_join
                          GROUP BY chat_id HAVING COUNT(handle_id) = 1
                      )
                )
                """
        case .group:
            conversationSQL = "EXISTS (SELECT 1 FROM chat_message_join cmj WHERE cmj.chat_id = ? AND cmj.message_id = m.rowid)"
        }

        for chunk in targetGUIDs.chunked(maxCount: 200) {
            // This query deliberately uses a GUID temp-value list instead of
            // an IN expression so bp: and p:N/ forms remain supported.
            let terms = chunk.map { _ in "(m.associated_message_guid = ? OR m.associated_message_guid = 'bp:' || ? OR m.associated_message_guid LIKE 'p:%/' || ?)" }
            let sql = """
                SELECT m.date, m.rowid, m.is_from_me, h.id,
                       m.associated_message_guid, m.associated_message_type
                FROM message m
                LEFT JOIN handle h ON m.handle_id = h.rowid
                WHERE (m.associated_message_type BETWEEN 2000 AND 2005
                       OR m.associated_message_type BETWEEN 3000 AND 3005)
                  AND \(conversationSQL)
                  AND (\(terms.joined(separator: " OR ")))
                ORDER BY m.date ASC, m.rowid ASC
                """
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                throw queryError(db, sql)
            }
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            switch contact.kind {
            case .oneOnOne(let handle):
                bindText(statement, index: index, value: handle)
                index += 1
            case .group(let chatRowID):
                sqlite3_bind_int64(statement, index, chatRowID)
                index += 1
            }
            for guid in chunk {
                bindText(statement, index: index, value: guid); index += 1
                bindText(statement, index: index, value: guid); index += 1
                bindText(statement, index: index, value: guid); index += 1
            }
            while true {
                try Task.checkCancellation()
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw queryError(db, sql) }
                let senderName: String?
                if contact.isGroup && sqlite3_column_type(statement, 3) != SQLITE_NULL,
                   let rawSender = stringValue(statement, column: 3), !rawSender.isEmpty {
                    senderName = resolver.displayName(for: rawSender) ?? rawSender
                } else {
                    senderName = nil
                }
                allRows.append(RawReactionRow(
                    rawDate: sqlite3_column_int64(statement, 0),
                    rowid: sqlite3_column_int64(statement, 1),
                    isFromMe: sqlite3_column_int(statement, 2) == 1,
                    senderName: senderName,
                    associatedGUID: stringValue(statement, column: 4) ?? "",
                    type: Int(sqlite3_column_int(statement, 5))
                ))
            }
        }

        allRows.sort { lhs, rhs in lhs.cursor < rhs.cursor }
        var reactions: [String: [String: MessageReaction]] = [:]
        for row in allRows {
            guard let kind = ReactionKind(rawType: row.type) else { continue }
            let target = MessageRepository.stripAssocGuidPrefix(row.associatedGUID)
            let reactorKey = row.isFromMe ? "me" : (row.senderName ?? "them")
            var bucket = reactions[target] ?? [:]
            if (2000...2005).contains(row.type) {
                bucket[reactorKey] = MessageReaction(
                    kind: kind,
                    isFromMe: row.isFromMe,
                    senderName: row.senderName
                )
            } else {
                bucket.removeValue(forKey: reactorKey)
            }
            reactions[target] = bucket
        }
        return reactions
    }

    private func streamSelectedMessages(
        contact: Contact,
        filter: DirectionFilter,
        searchQuery: String?,
        range: MessageRange?,
        includeReactions: Bool,
        context: QueryContext,
        batchSize: Int,
        onBatch: ([ChatMessage]) throws -> Void
    ) async throws {
        var cursor: MessageCursor?
        while true {
            try validate(context)
            let rows = try queryPrimary(
                contact: contact,
                filter: filter,
                before: nil,
                after: cursor,
                range: range,
                exact: nil,
                order: .ascending,
                limit: batchSize
            )
            guard !rows.isEmpty else { break }
            let hydrated = try hydrate(rows, contact: contact, includeReactions: includeReactions)
            try Task.checkCancellation()
            let selected: [ChatMessage]
            if let searchQuery, !searchQuery.isEmpty {
                selected = hydrated.filter { $0.text.localizedCaseInsensitiveContains(searchQuery) }
            } else {
                selected = hydrated
            }
            if !selected.isEmpty { try onBatch(selected) }
            cursor = rows.last?.cursor
            if rows.count < batchSize { break }
            try Task.checkCancellation()
            await Task.yield()
        }
        try validate(context)
    }

    private func selectionParts(_ scope: ExportScope) -> (searchQuery: String?, range: MessageRange?) {
        switch scope {
        case .fullConversation:
            return (nil, nil)
        case .searchResults(let query):
            return (query, nil)
        case .range(let range):
            return (nil, range)
        }
    }

    private func loadOneOnOneContacts() -> [Contact] {
        let sql = """
            SELECT h.id, MAX(m.date), COUNT(DISTINCT m.rowid)
            FROM handle h
            JOIN chat_handle_join chj ON h.rowid = chj.handle_id
            JOIN chat c ON chj.chat_id = c.rowid
            JOIN chat_message_join cmj ON c.rowid = cmj.chat_id
            JOIN message m ON cmj.message_id = m.rowid
            WHERE c.rowid IN (
                SELECT chat_id FROM chat_handle_join
                GROUP BY chat_id HAVING COUNT(handle_id) = 1
            )
            GROUP BY h.id
            """
        var results: [Contact] = []
        guard let statement = try? prepared(sql) else { return results }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let identifier = stringValue(statement, column: 0) ?? ""
            guard !identifier.isEmpty else { continue }
            let resolved = resolver.displayName(for: identifier)
            results.append(Contact(
                id: "handle:\(identifier)",
                kind: .oneOnOne(handle: identifier),
                displayName: resolved ?? identifier,
                subtitle: resolved == nil ? "" : identifier,
                lastMessageDate: Self.convertDate(sqlite3_column_int64(statement, 1)),
                messageCount: Int(sqlite3_column_int64(statement, 2))
            ))
        }
        return results
    }

    private func loadGroupContacts() -> [Contact] {
        let sql = """
            SELECT c.rowid, COALESCE(c.display_name, ''), MAX(m.date), COUNT(DISTINCT m.rowid)
            FROM chat c
            JOIN chat_message_join cmj ON c.rowid = cmj.chat_id
            JOIN message m ON cmj.message_id = m.rowid
            WHERE c.rowid IN (
                SELECT chat_id FROM chat_handle_join
                GROUP BY chat_id HAVING COUNT(handle_id) > 1
            )
            GROUP BY c.rowid
            """
        var results: [Contact] = []
        guard let statement = try? prepared(sql) else { return results }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let chatRowID = sqlite3_column_int64(statement, 0)
            let rawName = stringValue(statement, column: 1) ?? ""
            let participants = participantNames(forChat: chatRowID)
            let displayName = rawName.isEmpty
                ? (participants.isEmpty ? "Group Chat" : participants.joined(separator: ", "))
                : rawName
            results.append(Contact(
                id: "chat:\(chatRowID)",
                kind: .group(chatRowID: chatRowID),
                displayName: displayName,
                subtitle: rawName.isEmpty ? "\(participants.count) participants" : participants.joined(separator: ", "),
                lastMessageDate: Self.convertDate(sqlite3_column_int64(statement, 2)),
                messageCount: Int(sqlite3_column_int64(statement, 3))
            ))
        }
        return results
    }

    private func participantNames(forChat chatRowID: Int64) -> [String] {
        let sql = """
            SELECT h.id FROM handle h
            JOIN chat_handle_join chj ON chj.handle_id = h.rowid
            WHERE chj.chat_id = ? ORDER BY h.id
            """
        guard let statement = try? prepared(sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, chatRowID)
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let handle = stringValue(statement, column: 0) else { continue }
            names.append(resolver.displayName(for: handle) ?? handle)
        }
        return names
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw MessageRepositoryError.noDatabase }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw queryError(db, sql)
        }
        return statement
    }

    private func queryError(_ db: OpaquePointer, _ sql: String) -> MessageRepositoryError {
        MessageRepositoryError.queryFailed("\(String(cString: sqlite3_errmsg(db))) [\(sql)]")
    }

    private func replaceDestination(_ temporaryURL: URL, destination: URL) throws {
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryURL)
            } else {
                try fileManager.moveItem(at: temporaryURL, to: destination)
            }
        } catch {
            throw MessageRepositoryError.writeFailed(error.localizedDescription)
        }
    }

    /// Deletes every database copy this app has left in `directory`. Called at
    /// quit (all windows share one process) and at launch, which clears copies
    /// left by a crash or force quit.
    static func removeAllCopies(
        in directory: URL = FileManager.default.temporaryDirectory
    ) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(copyNamePrefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static let copyNamePrefix = "MessageExtract-"

    private static func removeCopiedDatabase(at path: String) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    private static func isReadableSQLiteDatabase(_ db: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT name FROM sqlite_master LIMIT 1",
            -1,
            &statement,
            nil
        ) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        return result == SQLITE_ROW || result == SQLITE_DONE
    }

    private static func stripAssocGuidPrefix(_ guid: String) -> String {
        if let slash = guid.firstIndex(of: "/"), guid.hasPrefix("p:") {
            return String(guid[guid.index(after: slash)...])
        }
        if guid.hasPrefix("bp:") { return String(guid.dropFirst(3)) }
        return guid
    }

    private static func convertDate(_ raw: Int64) -> Date {
        guard raw > 0 else { return .distantPast }
        let appleEpochOffset: TimeInterval = 978_307_200
        let seconds: TimeInterval = raw > 1_000_000_000_000
            ? TimeInterval(raw) / 1_000_000_000
            : TimeInterval(raw)
        return Date(timeIntervalSince1970: seconds + appleEpochOffset)
    }

    private func bindTuple(_ statement: OpaquePointer?, index: inout Int32, cursor: MessageCursor) {
        sqlite3_bind_int64(statement, index, cursor.rawDate); index += 1
        sqlite3_bind_int64(statement, index, cursor.rowid); index += 1
    }

    private func bindText(_ statement: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
    }

    private func stringValue(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: value)
    }

    private func blobData(_ statement: OpaquePointer?, column: Int32) -> Data? {
        let size = sqlite3_column_bytes(statement, column)
        guard size > 0, let bytes = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: bytes, count: Int(size))
    }

    deinit {
        if let db { sqlite3_close(db) }
        if let copiedDatabasePath { Self.removeCopiedDatabase(at: copiedDatabasePath) }
    }
}

private final class IncrementalExportWriter {
    private let contact: Contact
    private let options: ExportOptions
    private let messageCount: Int
    private var lastDayKey = ""
    private let timeFormatter: DateFormatter
    private let dayFormatter: DateFormatter

    init(contact: Contact, options: ExportOptions, messageCount: Int) {
        self.contact = contact
        self.options = options
        self.messageCount = messageCount
        timeFormatter = DateFormatter()
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        dayFormatter = DateFormatter()
        dayFormatter.dateStyle = .full
        dayFormatter.timeStyle = .none
    }

    func writeHeader(to handle: FileHandle) throws {
        let header: String
        switch options.format {
        case .txt:
            header = "Conversation with \(contact.displayName) (\(contact.id))\n"
                + String(repeating: "=", count: 60) + "\n\n"
        case .md:
            header = "# Conversation with \(contact.displayName)\n\n"
                + "_\(contact.id) · \(messageCount) message\(messageCount == 1 ? "" : "s")_\n\n"
        }
        try write(header, to: handle)
    }

    func write(_ messages: [ChatMessage], to handle: FileHandle) throws {
        var output = ""
        for message in messages {
            switch options.format {
            case .txt:
                output += plainMessage(message)
            case .md:
                output += markdownMessage(message)
            }
        }
        try write(output, to: handle)
    }

    private func plainMessage(_ message: ChatMessage) -> String {
        var output = ""
        if options.includeDateHeaders {
            let key = dayFormatter.string(from: message.date)
            if key != lastDayKey {
                if !lastDayKey.isEmpty { output += "\n" }
                output += "— \(key) —\n"
                lastDayKey = key
            }
        }
        let stamp = options.includeTimestamps ? "[\(timeFormatter.string(from: message.date))] " : ""
        let who = MessageExportFormatter.senderLabel(for: message, contact: contact, style: options.senderStyle)
        let service = MessageExportFormatter.serviceSuffix(message, include: options.includeServiceLabel)
        output += "\(stamp)\(who)\(service): \(MessageExportFormatter.messageBody(message))\n"
        if !message.reactions.isEmpty {
            output += "    \(MessageExportFormatter.reactionsLabel(message.reactions))\n"
        }
        return output
    }

    private func markdownMessage(_ message: ChatMessage) -> String {
        var output = ""
        if options.includeDateHeaders {
            let key = dayFormatter.string(from: message.date)
            if key != lastDayKey {
                output += "\n## \(key)\n\n"
                lastDayKey = key
            }
        }
        let stamp = options.includeTimestamps ? " _\(timeFormatter.string(from: message.date))_" : ""
        let who = MessageExportFormatter.senderLabel(for: message, contact: contact, style: options.senderStyle)
        let service = MessageExportFormatter.serviceSuffix(message, include: options.includeServiceLabel)
        let safeText = MessageExportFormatter.messageBody(message)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
        output += "- **\(who)\(service)**\(stamp): \(safeText)\n"
        if !message.reactions.isEmpty {
            output += "    - _\(MessageExportFormatter.reactionsLabel(message.reactions))_\n"
        }
        return output
    }

    private func write(_ string: String, to handle: FileHandle) throws {
        guard let data = string.data(using: .utf8) else {
            throw MessageRepositoryError.writeFailed("The export could not be encoded as UTF-8.")
        }
        try handle.write(contentsOf: data)
    }
}

private extension Array {
    func chunked(maxCount: Int) -> [[Element]] {
        guard !isEmpty else { return [] }
        var result: [[Element]] = []
        var index = startIndex
        while index < endIndex {
            let next = self.index(index, offsetBy: Swift.min(maxCount, distance(from: index, to: endIndex)))
            result.append(Array(self[index..<next]))
            index = next
        }
        return result
    }
}
