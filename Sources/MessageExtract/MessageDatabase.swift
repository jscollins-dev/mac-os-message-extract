import Combine
import Foundation

@MainActor
final class MessageDatabase: ObservableObject {
    @Published var contacts: [Contact] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published var databasePath: String?

    let repository: MessageRepository
    let resolver: ContactResolver
    private(set) var databaseGeneration: UInt64 = 0
    private var openRequestToken: UInt64 = 0

    static var defaultChatDBPath: String {
        (NSString(string: "~/Library/Messages/chat.db") as NSString).expandingTildeInPath
    }

    init(repository: MessageRepository? = nil) {
        let resolver = ContactResolver()
        if let demo = DemoMode.current { resolver.useDemoNames(demo.names) }
        self.resolver = resolver
        self.repository = repository ?? MessageRepository(resolver: resolver)
    }

    var pageSize: Int { repository.configuration.pageSize }

    func requestContactsAccess(completion: @escaping (Bool, Int) -> Void) {
        Task { [weak self] in
            guard let self else {
                completion(false, 0)
                return
            }
            let result = await repository.requestContactsAccess()
            if result.0, databasePath != nil {
                loadContacts()
            }
            completion(result.0, result.1)
        }
    }

    @discardableResult
    func tryOpenDefault(silent: Bool = true) -> Bool {
        // Screenshot mode must never reach the real Messages database.
        let path = DemoMode.current?.databasePath ?? Self.defaultChatDBPath
        guard Self.canReallyRead(path) else {
            if !silent {
                error = "Cannot read \((path as NSString).abbreviatingWithTildeInPath).\n\nGrant Full Disk Access to this app in System Settings → Privacy & Security → Full Disk Access, then click Connect again."
            }
            return false
        }
        openDatabase(at: path, silent: silent)
        return true
    }

    static func canReallyRead(_ path: String) -> Bool {
        MessageRepository.canReallyRead(path)
    }

    /// Starts a database switch. The generation increments before the async
    /// copy begins so every in-flight UI operation becomes stale immediately.
    func openDatabase(at path: String, silent: Bool = false) {
        openRequestToken &+= 1
        let requestToken = openRequestToken
        databaseGeneration &+= 1
        databasePath = nil
        contacts = []

        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await repository.openDatabase(at: path)
                guard requestToken == openRequestToken else { return }
                databasePath = path
                loadContacts()
            } catch {
                guard requestToken == openRequestToken else { return }
                if !silent { self.error = error.localizedDescription }
            }
        }
    }

    func loadContacts() {
        guard databasePath != nil else { return }
        let requestGeneration = databaseGeneration
        isLoading = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let results = try await repository.loadContacts()
                guard requestGeneration == databaseGeneration else { return }
                contacts = results
                isLoading = false
            } catch {
                guard requestGeneration == databaseGeneration else { return }
                isLoading = false
                self.error = error.localizedDescription
            }
        }
    }

    func loadNewestWindow(
        for contact: Contact,
        filter: DirectionFilter,
        pageSize: Int? = nil,
        generation: UInt64? = nil
    ) async throws -> MessageWindow {
        try validateGeneration(generation)
        let result = try await repository.loadNewestWindow(
            for: contact,
            filter: filter,
            pageSize: pageSize
        )
        try validateGeneration(generation)
        return result
    }

    func loadOlderWindow(
        for contact: Contact,
        before cursor: MessageCursor,
        filter: DirectionFilter,
        pageSize: Int? = nil,
        generation: UInt64? = nil
    ) async throws -> MessageWindow {
        try validateGeneration(generation)
        let result = try await repository.loadOlderWindow(
            for: contact,
            before: cursor,
            filter: filter,
            pageSize: pageSize
        )
        try validateGeneration(generation)
        return result
    }

    func loadNewerWindow(
        for contact: Contact,
        after cursor: MessageCursor,
        filter: DirectionFilter,
        pageSize: Int? = nil,
        generation: UInt64? = nil
    ) async throws -> MessageWindow {
        try validateGeneration(generation)
        let result = try await repository.loadNewerWindow(
            for: contact,
            after: cursor,
            filter: filter,
            pageSize: pageSize
        )
        try validateGeneration(generation)
        return result
    }

    func loadWindow(
        around cursor: MessageCursor,
        for contact: Contact,
        filter: DirectionFilter,
        pageSize: Int? = nil,
        generation: UInt64? = nil
    ) async throws -> MessageWindow {
        try validateGeneration(generation)
        let result = try await repository.loadWindow(
            around: cursor,
            for: contact,
            filter: filter,
            pageSize: pageSize
        )
        try validateGeneration(generation)
        return result
    }

    func search(
        for contact: Contact,
        query: String,
        after cursor: MessageCursor? = nil,
        filter: DirectionFilter,
        generation: UInt64? = nil
    ) async throws -> SearchWindow {
        try validateGeneration(generation)
        let result = try await repository.search(
            for: contact,
            query: query,
            after: cursor,
            filter: filter
        )
        try validateGeneration(generation)
        return result
    }

    func countMessages(
        for contact: Contact,
        filter: DirectionFilter,
        generation: UInt64? = nil
    ) async throws -> Int {
        try validateGeneration(generation)
        let result = try await repository.countMessages(for: contact, filter: filter)
        try validateGeneration(generation)
        return result
    }

    func count(
        for contact: Contact,
        selection: ExportSelection,
        generation: UInt64? = nil
    ) async throws -> Int {
        try validateGeneration(generation)
        let result = try await repository.count(for: contact, selection: selection)
        try validateGeneration(generation)
        return result
    }

    func export(
        selection: ExportSelection,
        for contact: Contact,
        options: ExportOptions,
        to destination: URL,
        generation: UInt64? = nil
    ) async throws -> MessageExportResult {
        try validateGeneration(generation)
        let result = try await repository.export(
            selection: selection,
            for: contact,
            options: options,
            to: destination
        )
        try validateGeneration(generation)
        return result
    }

    /// Compatibility formatter for callers that already have a bounded array.
    /// New UI exports use `export(selection:for:options:to:)` so the database
    /// can count and stream the selection without materializing it.
    func exportText(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        MessageExportFormatter.format(contact: contact, messages: messages, options: options)
    }

    nonisolated static func extractAttributedBodyText(_ data: Data) -> String? {
        let marker = Array("NSString".utf8)
        let bytes = [UInt8](data)
        guard bytes.count > marker.count else { return nil }

        var markerEnd = -1
        outer: for i in 0...(bytes.count - marker.count) {
            for j in 0..<marker.count where bytes[i + j] != marker[j] {
                continue outer
            }
            markerEnd = i + marker.count
            break
        }
        guard markerEnd > 0 else { return nil }

        var position = markerEnd
        let searchLimit = min(markerEnd + 32, bytes.count)
        while position < searchLimit {
            if bytes[position] == 0x2B {
                position += 1
                break
            }
            position += 1
        }
        guard position < bytes.count else { return nil }

        let lengthByte = bytes[position]
        let length: Int
        let textStart: Int
        if lengthByte < 0x80 {
            length = Int(lengthByte)
            textStart = position + 1
        } else if lengthByte == 0x81, position + 2 < bytes.count {
            length = Int(bytes[position + 1]) | (Int(bytes[position + 2]) << 8)
            textStart = position + 3
        } else if lengthByte == 0x82, position + 4 < bytes.count {
            length = Int(bytes[position + 1])
                | (Int(bytes[position + 2]) << 8)
                | (Int(bytes[position + 3]) << 16)
                | (Int(bytes[position + 4]) << 24)
            textStart = position + 5
        } else {
            return nil
        }

        guard length > 0, textStart + length <= bytes.count else { return nil }
        return String(data: data.subdata(in: textStart..<(textStart + length)), encoding: .utf8)
    }

    private func validateGeneration(_ expected: UInt64?) throws {
        if let expected, expected != databaseGeneration {
            throw MessageRepositoryError.staleGeneration
        }
    }
}

enum MessageExportFormatter {
    static func format(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        switch options.format {
        case .txt: return formatPlain(contact: contact, messages: messages, options: options)
        case .md: return formatMarkdown(contact: contact, messages: messages, options: options)
        }
    }

    static func senderLabel(for message: ChatMessage, contact: Contact, style: SenderStyle) -> String {
        if message.isFromMe { return "Me" }
        if let sender = message.senderName { return sender }
        switch style {
        case .meThem: return "Them"
        case .meName: return contact.displayName
        }
    }

    static func serviceSuffix(_ message: ChatMessage, include: Bool) -> String {
        include ? " (\(message.service))" : ""
    }

    static func messageBody(_ message: ChatMessage) -> String {
        var parts: [String] = []
        if !message.text.isEmpty { parts.append(message.text) }
        for attachment in message.attachments {
            parts.append("[\(attachment.isImage ? "image" : "attachment"): \(attachment.displayName)]")
        }
        return parts.isEmpty ? "[attachment]" : parts.joined(separator: " ")
    }

    static func reactionsLabel(_ reactions: [MessageReaction]) -> String {
        "↳ " + reactions.map { reaction in
            let who = reaction.isFromMe ? "Me" : (reaction.senderName ?? "Them")
            return "\(reaction.kind.emoji) \(who)"
        }.joined(separator: ", ")
    }

    private static func formatPlain(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        var output = "Conversation with \(contact.displayName) (\(contact.id))\n"
            + String(repeating: "=", count: 60) + "\n\n"
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        let day = DateFormatter()
        day.dateStyle = .full
        day.timeStyle = .none
        var lastDayKey = ""

        for message in messages {
            let key = day.string(from: message.date)
            if options.includeDateHeaders, key != lastDayKey {
                if !lastDayKey.isEmpty { output += "\n" }
                output += "— \(key) —\n"
                lastDayKey = key
            }
            let stamp = options.includeTimestamps ? "[\(time.string(from: message.date))] " : ""
            let who = senderLabel(for: message, contact: contact, style: options.senderStyle)
            let service = serviceSuffix(message, include: options.includeServiceLabel)
            output += "\(stamp)\(who)\(service): \(messageBody(message))\n"
            if !message.reactions.isEmpty {
                output += "    \(reactionsLabel(message.reactions))\n"
            }
        }
        return output
    }

    private static func formatMarkdown(contact: Contact, messages: [ChatMessage], options: ExportOptions) -> String {
        var output = "# Conversation with \(contact.displayName)\n\n"
            + "_\(contact.id) · \(messages.count) message\(messages.count == 1 ? "" : "s")_\n\n"
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        let day = DateFormatter()
        day.dateStyle = .full
        day.timeStyle = .none
        var lastDayKey = ""

        for message in messages {
            let key = day.string(from: message.date)
            if options.includeDateHeaders, key != lastDayKey {
                output += "\n## \(key)\n\n"
                lastDayKey = key
            }
            let stamp = options.includeTimestamps ? " _\(time.string(from: message.date))_" : ""
            let who = senderLabel(for: message, contact: contact, style: options.senderStyle)
            let service = serviceSuffix(message, include: options.includeServiceLabel)
            let safeText = messageBody(message)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "*", with: "\\*")
                .replacingOccurrences(of: "_", with: "\\_")
            output += "- **\(who)\(service)**\(stamp): \(safeText)\n"
            if !message.reactions.isEmpty {
                output += "    - _\(reactionsLabel(message.reactions))_\n"
            }
        }
        return output
    }
}
