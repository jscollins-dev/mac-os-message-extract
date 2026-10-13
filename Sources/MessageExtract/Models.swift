import Foundation

/// The stable keyset boundary for a stored Messages row.
///
/// Message dates are not unique, so every ordering and range operation uses
/// the raw date together with the SQLite rowid.
struct MessageCursor: Hashable, Comparable, Sendable {
    let rawDate: Int64
    let rowid: Int64

    init(rawDate: Int64, rowid: Int64) {
        self.rawDate = rawDate
        self.rowid = rowid
    }

    init(date: Int64, rowid: Int64) {
        self.init(rawDate: date, rowid: rowid)
    }

    var date: Int64 { rawDate }

    static func < (lhs: MessageCursor, rhs: MessageCursor) -> Bool {
        if lhs.rawDate != rhs.rawDate { return lhs.rawDate < rhs.rawDate }
        return lhs.rowid < rhs.rowid
    }
}

struct MessageRange: Hashable, Sendable {
    let lowerBound: MessageCursor
    let upperBound: MessageCursor

    init(_ first: MessageCursor, _ second: MessageCursor) {
        if first <= second {
            lowerBound = first
            upperBound = second
        } else {
            lowerBound = second
            upperBound = first
        }
    }

    init(start: MessageCursor, end: MessageCursor) {
        self.init(start, end)
    }

    var start: MessageCursor { lowerBound }
    var end: MessageCursor { upperBound }

    func contains(_ cursor: MessageCursor) -> Bool {
        lowerBound...upperBound ~= cursor
    }
}

struct MessageWindow: Sendable {
    let messages: [ChatMessage]
    let oldestCursor: MessageCursor?
    let newestCursor: MessageCursor?
    let hasOlder: Bool
    let hasNewer: Bool

    var oldest: MessageCursor? { oldestCursor }
    var newest: MessageCursor? { newestCursor }

    static let empty = MessageWindow(
        messages: [],
        oldestCursor: nil,
        newestCursor: nil,
        hasOlder: false,
        hasNewer: false
    )
}

struct SearchWindow: Sendable {
    let messages: [ChatMessage]
    let continuationCursor: MessageCursor?
    let hasMore: Bool

    var continuation: MessageCursor? { continuationCursor }

    static let empty = SearchWindow(messages: [], continuationCursor: nil, hasMore: false)
}

enum ExportScope: Hashable, Sendable {
    case fullConversation
    case searchResults(query: String)
    case range(MessageRange)
}

struct ExportSelection: Hashable, Sendable {
    let filter: DirectionFilter
    let scope: ExportScope

    init(filter: DirectionFilter, scope: ExportScope) {
        self.filter = filter
        self.scope = scope
    }
}

struct Contact: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case oneOnOne(handle: String)
        case group(chatRowID: Int64)
    }

    let id: String              // "handle:<id>" or "chat:<rowid>" — sidebar row identity
    let kind: Kind
    let displayName: String
    /// Secondary line under the name (phone/email for 1:1s, participant
    /// summary for groups). Empty when there's nothing meaningful to show.
    let subtitle: String
    let lastMessageDate: Date?
    let messageCount: Int

    var isGroup: Bool {
        if case .group = kind { return true }
        return false
    }
}

/// A tapback (iMessage reaction) applied to a message. iMessage stores
/// these as separate message rows with `associated_message_type` 2000–2005
/// (add) or 3000–3005 (remove), which we collapse into the target message.
enum ReactionKind: Hashable, Sendable {
    case love, like, dislike, laugh, emphasis, question

    init?(rawType: Int) {
        // Add variants live in 2000–2005; remove variants in 3000–3005.
        switch rawType % 1000 {
        case 0: self = .love
        case 1: self = .like
        case 2: self = .dislike
        case 3: self = .laugh
        case 4: self = .emphasis
        case 5: self = .question
        default: return nil
        }
    }

    var emoji: String {
        switch self {
        case .love:     return "❤️"
        case .like:     return "👍"
        case .dislike:  return "👎"
        case .laugh:    return "😂"
        case .emphasis: return "‼️"
        case .question: return "❓"
        }
    }

    var label: String {
        switch self {
        case .love:     return "Loved"
        case .like:     return "Liked"
        case .dislike:  return "Disliked"
        case .laugh:    return "Laughed at"
        case .emphasis: return "Emphasized"
        case .question: return "Questioned"
        }
    }
}

struct MessageReaction: Hashable, Sendable {
    let kind: ReactionKind
    let isFromMe: Bool
    /// Display name of the reactor for received reactions in group chats.
    /// Nil for 1:1 and for reactions from me.
    let senderName: String?
}

struct MessageAttachment: Hashable, Sendable {
    /// Resolved absolute filesystem path (tilde expanded).
    let path: String
    let mimeType: String?
    let transferName: String?

    var isImage: Bool {
        guard let mimeType else { return false }
        return mimeType.hasPrefix("image/")
    }

    var displayName: String {
        transferName ?? (path as NSString).lastPathComponent
    }
}

struct ChatMessage: Identifiable, Sendable {
    let id: Int
    let cursor: MessageCursor
    let text: String
    let date: Date
    let isFromMe: Bool
    let service: String
    /// Resolved sender display name for received messages in group chats.
    /// Nil for 1:1 conversations and for messages from me.
    let senderName: String?
    let reactions: [MessageReaction]
    let attachments: [MessageAttachment]

    init(
        id: Int,
        text: String,
        date: Date,
        isFromMe: Bool,
        service: String,
        senderName: String?,
        reactions: [MessageReaction],
        attachments: [MessageAttachment],
        cursor: MessageCursor? = nil
    ) {
        self.id = id
        self.cursor = cursor ?? MessageCursor(
            rawDate: Int64((date.timeIntervalSince1970 - 978_307_200) * 1_000_000_000),
            rowid: Int64(id)
        )
        self.text = text
        self.date = date
        self.isFromMe = isFromMe
        self.service = service
        self.senderName = senderName
        self.reactions = reactions
        self.attachments = attachments
    }
}

enum DirectionFilter: String, CaseIterable, Hashable, Sendable {
    case all = "All"
    case sent = "Sent"
    case received = "Received"

    func matches(_ message: ChatMessage) -> Bool {
        switch self {
        case .all: return true
        case .sent: return message.isFromMe
        case .received: return !message.isFromMe
        }
    }
}
