import Foundation
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case txt = "Plain Text"
    case md = "Markdown"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .txt: return "txt"
        case .md: return "md"
        }
    }

    var contentType: UTType {
        switch self {
        case .txt: return .plainText
        case .md: return UTType(filenameExtension: "md") ?? .plainText
        }
    }
}

enum SenderStyle: String, CaseIterable, Identifiable, Sendable {
    case meName = "Me / Contact Name"
    case meThem = "Me / Them"
    var id: String { rawValue }
}

struct ExportOptions: Sendable {
    var format: ExportFormat = .txt
    var includeTimestamps: Bool = true
    var includeDateHeaders: Bool = true
    var includeServiceLabel: Bool = false
    var senderStyle: SenderStyle = .meName
}
