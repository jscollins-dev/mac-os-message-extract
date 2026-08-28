import SwiftUI

struct ContactRow: View {
    let contact: Contact

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private static let absoluteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private func lastMessageLabel(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        if days < 7 {
            return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
        }
        return Self.absoluteFormatter.string(from: date)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: contact.isGroup ? "person.3.fill" : "person.fill")
                .font(.system(size: 14))
                .foregroundStyle(contact.isGroup ? Color.purple : Color.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(contact.displayName)
                    .font(.body)
                    .lineLimit(1)
                HStack {
                    if !contact.subtitle.isEmpty {
                        Text(contact.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let date = contact.lastMessageDate {
                        Text(lastMessageLabel(date))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}
