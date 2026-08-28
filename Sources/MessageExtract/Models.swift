import Foundation

struct Contact: Identifiable, Hashable {
    enum Kind: Hashable {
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
enum ReactionKind: Hashable {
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

struct MessageReaction: Hashable {
    let kind: ReactionKind
    let isFromMe: Bool
    /// Display name of the reactor for received reactions in group chats.
    /// Nil for 1:1 and for reactions from me.
    let senderName: String?
}

struct MessageAttachment: Hashable {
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

struct ChatMessage: Identifiable {
    let id: Int
    let text: String
    let date: Date
    let isFromMe: Bool
    let service: String
    /// Resolved sender display name for received messages in group chats.
    /// Nil for 1:1 conversations and for messages from me.
    let senderName: String?
    let reactions: [MessageReaction]
    let attachments: [MessageAttachment]
}

enum DirectionFilter: String, CaseIterable {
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
