import SwiftUI

struct ExportOptionsSheet: View {
    @Binding var options: ExportOptions
    let messageCount: Int
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Export Conversation")
                    .font(.headline)
                Text("\(messageCount) message\(messageCount == 1 ? "" : "s") will be exported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Form {
                Section {
                    Picker("Format", selection: $options.format) {
                        ForEach(ExportFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    Picker("Sender labels", selection: $options.senderStyle) {
                        ForEach(SenderStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                }

                Section("Include") {
                    Toggle("Timestamps", isOn: $options.includeTimestamps)
                    Toggle("Date headers", isOn: $options.includeDateHeaders)
                    Toggle("Service label (iMessage, SMS, RCS)", isOn: $options.includeServiceLabel)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Export…", action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(messageCount == 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 440)
    }
}
