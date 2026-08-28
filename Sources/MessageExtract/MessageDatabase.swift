import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

class MessageDatabase: ObservableObject {
    @Published var contacts: [Contact] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published var databasePath: String?

    private var db: OpaquePointer?
    let resolver = ContactResolver()

    static var defaultChatDBPath: String {
        (NSString(string: "~/Library/Messages/chat.db") as NSString).expandingTildeInPath
    }

    /// Used by the onboarding flow. Asks for Contacts access and reports
    /// back (granted, unique-contact-count). If contacts are resolved after
    /// the database has already been opened, we also refresh the sidebar.
    func requestContactsAccess(completion: @escaping (Bool, Int) -> Void) {
        resolver.requestAccess { [weak self] granted in
            guard let self else {
                completion(granted, 0)
                return
            }
            let count = self.resolver.uniqueContactCount
            if granted && self.db != nil {
                self.loadContacts()
            }
            completion(granted, count)
        }
    }

    /// Attempts to open the default Messages database silently.
    /// Returns true on success, false if the file can't be read (e.g. no FDA).
    @discardableResult
    func tryOpenDefault(silent: Bool = true) -> Bool {
        let path = Self.defaultChatDBPath
        guard Self.canReallyRead(path) else {
            if !silent {
                self.error = "Cannot read ~/Library/Messages/chat.db.\n\nGrant Full Disk Access to this app in System Settings → Privacy & Security → Full Disk Access, then click Connect again."
            }
            return false
        }
        openDatabase(at: path, silent: silent)
        return databasePath != nil
    }

    /// TCC-aware readability check — opens `chat.db` with SQLite and runs a
    /// trivial query against it. `FileManager.isReadableFile` reports POSIX
    /// permissions only, and even a FileHandle byte-read can give false
    /// positives depending on how TCC gates the path. Using SQLite here
    /// exactly matches what the rest of the app does, so the two can't
    /// disagree.
    static func canReallyRead(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { if db != nil { sqlite3_close(db) } }
        guard openResult == SQLITE_OK, db != nil else { return false }

        var stmt: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(
            db,
            "SELECT name FROM sqlite_master LIMIT 1",
            -1,
            &stmt,
            nil
        )
        defer { sqlite3_finalize(stmt) }
        guard prepareResult == SQLITE_OK else { return false }

        // Actually step so TCC enforcement kicks in (open can succeed
        // without touching file content; step forces a real read).
        let stepResult = sqlite3_step(stmt)
        return stepResult == SQLITE_ROW || stepResult == SQLITE_DONE
    }

    func openDatabase(at path: String, silent: Bool = false) {
        let tempPath = NSTemporaryDirectory() + "chat_extract_copy.db"

        // Remove any previous copies
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: tempPath + suffix)
        }

        // Copy the main db and WAL/SHM sidecars so SQLite sees consistent data
        do {
            try FileManager.default.copyItem(atPath: path, toPath: tempPath)
            for suffix in ["-wal", "-shm"] {
                let src = path + suffix
                if FileManager.default.fileExists(atPath: src) {
                    try FileManager.default.copyItem(atPath: src, toPath: tempPath + suffix)
                }
            }
        } catch {
            if !silent {
                self.error = "Could not copy database: \(error.localizedDescription)\n\nMake sure the app has Full Disk Access in System Settings → Privacy & Security → Full Disk Access."
            }
            return
        }

        if let existingDb = db {
            sqlite3_close(existingDb)
            db = nil
        }

        if sqlite3_open_v2(tempPath, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
            if !silent {
                self.error = "Could not open database."
            }
            return
        }

        databasePath = path
        // Ask for Contacts access before loading so resolved names are
        // available on first render. If denied, handles stay as raw
        // phone numbers / emails.
        resolver.requestAccess { [weak self] _ in
            self?.loadContacts()
        }
    }

    func loadContacts() {
        isLoading = true
        contacts = []

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, let db = self.db else { return }

            var results: [Contact] = []
            results.append(contentsOf: self.loadOneOnOneContacts(db: db))
            results.append(contentsOf: self.loadGroupContacts(db: db))
            results.sort { ($0.lastMessageDate ?? .distantPast) > ($1.lastMessageDate ?? .distantPast) }

            DispatchQueue.main.async {
                self.contacts = results
                self.isLoading = false
            }
        }
    }

    /// 1:1 conversations keyed by handle. We consider a chat a 1:1 if it
    /// has exactly one participant; this matches how Messages.app groups
    /// iMessage+SMS rows for the same phone number.
    private func loadOneOnOneContacts(db: OpaquePointer) -> [Contact] {
        let query = """
            SELECT
                h.id AS identifier,
                MAX(m.date) AS last_date,
                COUNT(DISTINCT m.rowid) AS msg_count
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

        var statement: OpaquePointer?
        var results: [Contact] = []

        if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
            while sqlite3_step(statement) == SQLITE_ROW {
                let identifier = sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
                let rawDate = sqlite3_column_int64(statement, 1)
                let count = Int(sqlite3_column_int(statement, 2))
                guard !identifier.isEmpty else { continue }

                let resolvedName = self.resolver.displayName(for: identifier)
                let displayName = resolvedName ?? identifier
                let subtitle = (resolvedName != nil) ? identifier : ""

                results.append(Contact(
                    id: "handle:\(identifier)",
                    kind: .oneOnOne(handle: identifier),
                    displayName: displayName,
                    subtitle: subtitle,
                    lastMessageDate: Self.convertDate(rawDate),
                    messageCount: count
                ))
            }
        }
        sqlite3_finalize(statement)
        return results
    }

    /// Group chats keyed by chat.rowid. Participants are resolved through
    /// the Contacts store where possible; otherwise the raw handle is used.
    private func loadGroupContacts(db: OpaquePointer) -> [Contact] {
        let query = """
            SELECT
                c.rowid AS chat_rowid,
                COALESCE(c.display_name, '') AS chat_display_name,
                MAX(m.date) AS last_date,
                COUNT(DISTINCT m.rowid) AS msg_count
            FROM chat c
            JOIN chat_message_join cmj ON c.rowid = cmj.chat_id
            JOIN message m ON cmj.message_id = m.rowid
            WHERE c.rowid IN (
                SELECT chat_id FROM chat_handle_join
                GROUP BY chat_id HAVING COUNT(handle_id) > 1
            )
            GROUP BY c.rowid
        """

        var statement: OpaquePointer?
        var results: [Contact] = []

        if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
            while sqlite3_step(statement) == SQLITE_ROW {
                let chatRowID = sqlite3_column_int64(statement, 0)
                let rawName = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
                let rawDate = sqlite3_column_int64(statement, 2)
                let count = Int(sqlite3_column_int(statement, 3))

                let participants = self.participantNames(forChat: chatRowID, db: db)
                let displayName: String
                if !rawName.isEmpty {
                    displayName = rawName
                } else if !participants.isEmpty {
                    displayName = participants.joined(separator: ", ")
                } else {
                    displayName = "Group Chat"
                }
                let subtitle = rawName.isEmpty
                    ? "\(participants.count) participants"
                    : participants.joined(separator: ", ")

                results.append(Contact(
                    id: "chat:\(chatRowID)",
                    kind: .group(chatRowID: chatRowID),
                    displayName: displayName,
                    subtitle: subtitle,
                    lastMessageDate: Self.convertDate(rawDate),
                    messageCount: count
                ))
            }
        }
        sqlite3_finalize(statement)
        return results
    }

    /// Fetches participant display names for a group chat, resolved against
    /// the Contacts store when available. Falls back to the raw handle.
    private func participantNames(forChat chatRowID: Int64, db: OpaquePointer) -> [String] {
        let query = """
            SELECT h.id FROM handle h
            JOIN chat_handle_join chj ON chj.handle_id = h.rowid
            WHERE chj.chat_id = ?
            ORDER BY h.id
        """
        var statement: OpaquePointer?
        var names: [String] = []
        if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
            sqlite3_bind_int64(statement, 1, chatRowID)
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let cStr = sqlite3_column_text(statement, 0) else { continue }
                let handle = String(cString: cStr)
                let resolved = self.resolver.displayName(for: handle) ?? handle
                names.append(resolved)
            }
        }
        sqlite3_finalize(statement)
        return names
    }

    /// Loads the conversation. Pass `limit` to fetch only the most recent
    /// N messages (used to render large threads quickly while the full
    /// history loads in the background).
    func loadMessages(for contact: Contact, limit: Int? = nil) -> [ChatMessage] {
        guard let db else { return [] }

        // When limited, sort DESC + LIMIT in SQL (so SQLite picks the tail
        // efficiently) and reverse to chronological order in memory.
        let orderAndLimit = limit.map { " ORDER BY m.date DESC LIMIT \($0)" }
            ?? " ORDER BY m.date ASC"

        let query: String
        let bindString: String?
        let bindInt: Int64?
        let includeSender: Bool

        switch contact.kind {
        case .oneOnOne(let handle):
            query = """
                SELECT
                    m.rowid,
                    m.text,
                    m.attributedBody,
                    m.date,
                    m.is_from_me,
                    COALESCE(m.service, 'iMessage'),
                    m.cache_has_attachments,
                    NULL AS sender_handle,
                    m.guid,
                    m.associated_message_guid,
                    m.associated_message_type
                FROM message m
                WHERE m.rowid IN (
                    SELECT cmj.message_id
                    FROM chat_message_join cmj
                    JOIN chat_handle_join chj ON cmj.chat_id = chj.chat_id
                    JOIN handle h ON chj.handle_id = h.rowid
                    WHERE h.id = ?
                )
                \(orderAndLimit)
            """
            bindString = handle
            bindInt = nil
            includeSender = false
        case .group(let chatRowID):
            query = """
                SELECT
                    m.rowid,
                    m.text,
                    m.attributedBody,
                    m.date,
                    m.is_from_me,
                    COALESCE(m.service, 'iMessage'),
                    m.cache_has_attachments,
                    h.id AS sender_handle,
                    m.guid,
                    m.associated_message_guid,
                    m.associated_message_type
                FROM message m
                JOIN chat_message_join cmj ON cmj.message_id = m.rowid
                LEFT JOIN handle h ON m.handle_id = h.rowid
                WHERE cmj.chat_id = ?
                \(orderAndLimit)
            """
            bindString = nil
            bindInt = chatRowID
            includeSender = true
        }

        // Intermediate row shape: keeps the raw guid + assoc_* so we can
        // partition into real messages vs tapbacks after the scan.
        struct RawRow {
            let rowid: Int
            var text: String
            let date: Date
            let isFromMe: Bool
            let service: String
            let hasAttachments: Bool
            let senderName: String?
            let guid: String?
            let assocGuid: String?
            let assocType: Int
        }

        var statement: OpaquePointer?
        var rows: [RawRow] = []

        if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
            if let bindString {
                sqlite3_bind_text(statement, 1, bindString, -1, SQLITE_TRANSIENT)
            }
            if let bindInt {
                sqlite3_bind_int64(statement, 1, bindInt)
            }

            while sqlite3_step(statement) == SQLITE_ROW {
                let rowid = Int(sqlite3_column_int64(statement, 0))

                var text = ""
                if let cStr = sqlite3_column_text(statement, 1) {
                    text = String(cString: cStr)
                }

                if text.isEmpty {
                    let blobBytes = sqlite3_column_blob(statement, 2)
                    let blobSize = sqlite3_column_bytes(statement, 2)
                    if let blobBytes, blobSize > 0 {
                        let data = Data(bytes: blobBytes, count: Int(blobSize))
                        if let extracted = Self.extractAttributedBodyText(data) {
                            text = extracted
                        }
                    }
                }

                let rawDate = sqlite3_column_int64(statement, 3)
                let isFromMe = sqlite3_column_int(statement, 4) == 1
                let service = sqlite3_column_text(statement, 5).map { String(cString: $0) } ?? "iMessage"
                let hasAttachments = sqlite3_column_int(statement, 6) == 1

                var senderName: String?
                if includeSender && !isFromMe,
                   let cStr = sqlite3_column_text(statement, 7) {
                    let handle = String(cString: cStr)
                    senderName = self.resolver.displayName(for: handle) ?? handle
                }

                let guid = sqlite3_column_text(statement, 8).map { String(cString: $0) }
                let assocGuid = sqlite3_column_text(statement, 9).map { String(cString: $0) }
                let assocType = Int(sqlite3_column_int(statement, 10))

                rows.append(RawRow(
                    rowid: rowid,
                    text: text,
                    date: Self.convertDate(rawDate),
                    isFromMe: isFromMe,
                    service: service,
                    hasAttachments: hasAttachments,
                    senderName: senderName,
                    guid: guid,
                    assocGuid: assocGuid,
                    assocType: assocType
                ))
            }
        }
        sqlite3_finalize(statement)

        // Limited queries fetch DESC for SQLite efficiency — flip back so
        // downstream code sees chronological order.
        if limit != nil { rows.reverse() }

        // Split tapbacks off. We collapse them per (targetGuid, reactorKey):
        // later rows win, and a "remove" type (3000–3005) drops the prior add.
        // This mirrors how Messages.app presents the current sticker set.
        var reactionsByTarget: [String: [String: MessageReaction]] = [:]
        var realRows: [RawRow] = []

        for row in rows {
            guard row.assocType != 0,
                  let targetGuid = row.assocGuid,
                  let kind = ReactionKind(rawType: row.assocType)
            else {
                if row.assocType == 0 {
                    realRows.append(row)
                }
                // Non-reaction assoc types (stickers etc.) are skipped entirely
                // rather than displayed as opaque placeholder text.
                continue
            }

            // assoc_guid sometimes carries a "p:N/" or "bp:" prefix pointing at
            // a specific part of a multi-part message. Strip it so we can key
            // by the parent's guid.
            let cleanTarget = Self.stripAssocGuidPrefix(targetGuid)
            let reactorKey = row.isFromMe ? "me" : (row.senderName ?? "them")
            let isAdd = (2000...2005).contains(row.assocType)

            var bucket = reactionsByTarget[cleanTarget] ?? [:]
            if isAdd {
                bucket[reactorKey] = MessageReaction(
                    kind: kind,
                    isFromMe: row.isFromMe,
                    senderName: row.senderName
                )
            } else {
                bucket.removeValue(forKey: reactorKey)
            }
            reactionsByTarget[cleanTarget] = bucket
        }

        // Fetch attachments in bulk — only for rows the message table flagged
        // as having any. Skipping plain text rows keeps the IN-list small
        // (typical: a few dozen vs. several thousand) and the prepare cheap.
        let attachmentIDs = realRows.compactMap { $0.hasAttachments ? $0.rowid : nil }
        let attachmentMap = loadAttachments(forMessageIDs: attachmentIDs, db: db)

        var results: [ChatMessage] = []
        results.reserveCapacity(realRows.count)
        for row in realRows {
            let atts = attachmentMap[row.rowid] ?? []
            // Object Replacement Char is iMessage's placeholder where
            // attachments were inlined. Strip it — we render them ourselves.
            let cleanedText = row.text
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Skip the row entirely only when it carries nothing to show.
            if cleanedText.isEmpty && atts.isEmpty && !row.hasAttachments {
                continue
            }

            let reactions: [MessageReaction]
            if let guid = row.guid, let bucket = reactionsByTarget[guid] {
                // Stable sort for deterministic rendering.
                reactions = bucket.values.sorted { lhs, rhs in
                    if lhs.isFromMe != rhs.isFromMe { return !lhs.isFromMe }
                    return (lhs.senderName ?? "") < (rhs.senderName ?? "")
                }
            } else {
                reactions = []
            }

            results.append(ChatMessage(
                id: row.rowid,
                text: cleanedText,
                date: row.date,
                isFromMe: row.isFromMe,
                service: row.service,
                senderName: row.senderName,
                reactions: reactions,
                attachments: atts
            ))
        }
        return results
    }

    /// Strips the "p:N/" or "bp:" prefix Messages adds to `associated_message_guid`
    /// when a tapback targets a specific part of a multi-part message.
    private static func stripAssocGuidPrefix(_ guid: String) -> String {
        if let slash = guid.firstIndex(of: "/"), guid.hasPrefix("p:") {
            return String(guid[guid.index(after: slash)...])
        }
        if guid.hasPrefix("bp:") {
            return String(guid.dropFirst(3))
        }
        return guid
    }

    /// Bulk-loads attachments for a set of message rowids, returning a map
    /// from message id → ordered attachments. Paths are tilde-expanded so
    /// callers can hand them straight to `NSImage(contentsOfFile:)`.
    private func loadAttachments(forMessageIDs ids: [Int], db: OpaquePointer) -> [Int: [MessageAttachment]] {
        guard !ids.isEmpty else { return [:] }

        // SQLite has no native IN-list binding; build the placeholders.
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let query = """
            SELECT
                maj.message_id,
                a.filename,
                a.mime_type,
                a.transfer_name
            FROM message_attachment_join maj
            JOIN attachment a ON maj.attachment_id = a.rowid
            WHERE maj.message_id IN (\(placeholders))
        """

        var statement: OpaquePointer?
        var map: [Int: [MessageAttachment]] = [:]

        if sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK {
            for (index, id) in ids.enumerated() {
                sqlite3_bind_int64(statement, Int32(index + 1), Int64(id))
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                let messageID = Int(sqlite3_column_int64(statement, 0))
                guard let cPath = sqlite3_column_text(statement, 1) else { continue }
                let rawPath = String(cString: cPath)
                let expanded = (rawPath as NSString).expandingTildeInPath
                let mime = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                let transfer = sqlite3_column_text(statement, 3).map { String(cString: $0) }
                let att = MessageAttachment(
                    path: expanded,
                    mimeType: mime,
                    transferName: transfer
                )
                map[messageID, default: []].append(att)
            }
        }
        sqlite3_finalize(statement)
        return map
    }

    /// Extract text from the `attributedBody` column — a legacy typedstream
    /// (NSArchiver) blob containing an NSAttributedString. Scans for the NSString
    /// marker and reads the length-prefixed UTF-8 bytes that follow.
    static func extractAttributedBodyText(_ data: Data) -> String? {
        let marker = Array("NSString".utf8)
        let bytes = [UInt8](data)
        guard bytes.count > marker.count else { return nil }

        // Find "NSString" in the blob
        var markerEnd = -1
        outer: for i in 0...(bytes.count - marker.count) {
            for j in 0..<marker.count where bytes[i + j] != marker[j] {
                continue outer
            }
            markerEnd = i + marker.count
            break
        }
        guard markerEnd > 0 else { return nil }

        // Skip past class-hierarchy bytes until we hit the length marker (0x2B = '+')
        // which introduces the actual string bytes in typedstream format.
        var pos = markerEnd
        let searchLimit = min(markerEnd + 32, bytes.count)
        while pos < searchLimit {
            if bytes[pos] == 0x2B {
                pos += 1
                break
            }
            pos += 1
        }
        guard pos < bytes.count else { return nil }

        // Read length: <0x80 = single byte, 0x81 = 16-bit LE, 0x82 = 32-bit LE
        let lenByte = bytes[pos]
        let length: Int
        let textStart: Int
        if lenByte < 0x80 {
            length = Int(lenByte)
            textStart = pos + 1
        } else if lenByte == 0x81, pos + 2 < bytes.count {
            length = Int(bytes[pos + 1]) | (Int(bytes[pos + 2]) << 8)
            textStart = pos + 3
        } else if lenByte == 0x82, pos + 4 < bytes.count {
            length = Int(bytes[pos + 1])
                | (Int(bytes[pos + 2]) << 8)
                | (Int(bytes[pos + 3]) << 16)
                | (Int(bytes[pos + 4]) << 24)
            textStart = pos + 5
        } else {
            return nil
        }

        guard length > 0, textStart + length <= bytes.count else { return nil }
        let stringData = data.subdata(in: textStart..<(textStart + length))
        return String(data: stringData, encoding: .utf8)
    }

    func exportText(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        switch options.format {
        case .txt: return Self.formatPlain(contact: contact, messages: messages, options: options)
        case .md:  return Self.formatMarkdown(contact: contact, messages: messages, options: options)
        }
    }

    private static func senderLabel(for msg: ChatMessage, contact: Contact, style: SenderStyle) -> String {
        if msg.isFromMe { return "Me" }
        // In group chats we always want the actual sender, regardless of style —
        // "Them" or the chat name would lose the information that makes a group
        // transcript readable.
        if let sender = msg.senderName { return sender }
        switch style {
        case .meThem: return "Them"
        case .meName: return contact.displayName
        }
    }

    private static func serviceSuffix(_ msg: ChatMessage, include: Bool) -> String {
        guard include else { return "" }
        return " (\(msg.service))"
    }

    private static func formatPlain(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        let header = "Conversation with \(contact.displayName) (\(contact.id))\n"
            + String(repeating: "=", count: 60) + "\n\n"

        let time = DateFormatter(); time.dateStyle = .none; time.timeStyle = .short
        let day  = DateFormatter(); day.dateStyle  = .full; day.timeStyle  = .none

        var out = header
        var lastDayKey = ""
        for msg in messages {
            if options.includeDateHeaders {
                let key = day.string(from: msg.date)
                if key != lastDayKey {
                    if !lastDayKey.isEmpty { out += "\n" }
                    out += "— \(key) —\n"
                    lastDayKey = key
                }
            }
            let stamp = options.includeTimestamps ? "[\(time.string(from: msg.date))] " : ""
            let who = senderLabel(for: msg, contact: contact, style: options.senderStyle)
            let svc = serviceSuffix(msg, include: options.includeServiceLabel)
            let body = messageBody(msg)
            out += "\(stamp)\(who)\(svc): \(body)\n"
            if !msg.reactions.isEmpty {
                out += "    \(reactionsLabel(msg.reactions))\n"
            }
        }
        return out
    }

    /// Returns the displayable message body, falling back to an attachment
    /// placeholder list when the message has no text. Non-image attachments
    /// always get a trailing marker so the export reflects what the user saw.
    private static func messageBody(_ msg: ChatMessage) -> String {
        var parts: [String] = []
        if !msg.text.isEmpty {
            parts.append(msg.text)
        }
        for att in msg.attachments {
            parts.append("[\(att.isImage ? "image" : "attachment"): \(att.displayName)]")
        }
        if parts.isEmpty {
            return "[attachment]"
        }
        return parts.joined(separator: " ")
    }

    private static func reactionsLabel(_ reactions: [MessageReaction]) -> String {
        let parts = reactions.map { r -> String in
            let who = r.isFromMe ? "Me" : (r.senderName ?? "Them")
            return "\(r.kind.emoji) \(who)"
        }
        return "↳ " + parts.joined(separator: ", ")
    }

    private static func formatMarkdown(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        let time = DateFormatter(); time.dateStyle = .none; time.timeStyle = .short
        let day  = DateFormatter(); day.dateStyle  = .full; day.timeStyle  = .none

        var out = "# Conversation with \(contact.displayName)\n\n"
        out += "_\(contact.id) · \(messages.count) message\(messages.count == 1 ? "" : "s")_\n\n"

        var lastDayKey = ""
        for msg in messages {
            if options.includeDateHeaders {
                let key = day.string(from: msg.date)
                if key != lastDayKey {
                    out += "\n## \(key)\n\n"
                    lastDayKey = key
                }
            }
            let stamp = options.includeTimestamps ? " _\(time.string(from: msg.date))_" : ""
            let who = senderLabel(for: msg, contact: contact, style: options.senderStyle)
            let svc = serviceSuffix(msg, include: options.includeServiceLabel)
            // Escape markdown special chars that would wreck the line in most renderers.
            let safeText = messageBody(msg)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "*", with: "\\*")
                .replacingOccurrences(of: "_", with: "\\_")
            out += "- **\(who)\(svc)**\(stamp): \(safeText)\n"
            if !msg.reactions.isEmpty {
                out += "    - _\(reactionsLabel(msg.reactions))_\n"
            }
        }
        return out
    }

    private static func convertDate(_ raw: Int64) -> Date {
        guard raw > 0 else { return Date.distantPast }
        let appleEpochOffset: TimeInterval = 978307200
        // Nanoseconds if value is very large (post-~2001 in ns would be > 1e12)
        let seconds: TimeInterval = raw > 1_000_000_000_000
            ? TimeInterval(raw) / 1_000_000_000
            : TimeInterval(raw)
        return Date(timeIntervalSince1970: seconds + appleEpochOffset)
    }

    deinit {
        sqlite3_close(db)
    }
}
