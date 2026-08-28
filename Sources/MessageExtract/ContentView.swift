import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var database = MessageDatabase()
    @State private var selectedContact: Contact?
    @State private var searchText = ""
    @State private var directionFilter = DirectionFilter.all
    @State private var messages: [ChatMessage] = []
    @State private var isLoadingMessages = false
    @State private var exportRequest: ExportRequest?
    @State private var exportOptions = ExportOptions()
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var showOnboarding = false

    var filteredContacts: [Contact] {
        guard !searchText.isEmpty else { return database.contacts }
        return database.contacts.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText) ||
            $0.id.localizedCaseInsensitiveContains(searchText)
        }
    }

    var filteredMessages: [ChatMessage] {
        messages.filter { directionFilter.matches($0) }
    }

    var body: some View {
        NavigationSplitView {
            sidebarContent
        } detail: {
            detailContent
        }
        .onAppear {
            if !hasCompletedOnboarding {
                showOnboarding = true
            } else if database.databasePath == nil {
                database.tryOpenDefault(silent: true)
            }
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(database: database) {
                hasCompletedOnboarding = true
                showOnboarding = false
                if database.databasePath == nil {
                    database.tryOpenDefault(silent: true)
                }
            }
        }
        .onChange(of: selectedContact) { _, contact in
            loadMessages(for: contact)
        }
        .alert("Error", isPresented: .constant(database.error != nil)) {
            Button("OK") { database.error = nil }
        } message: {
            Text(database.error ?? "")
        }
        .sheet(item: $exportRequest) { request in
            ExportOptionsSheet(
                options: $exportOptions,
                messageCount: request.messages.count,
                onCancel: { exportRequest = nil },
                onConfirm: {
                    let pending = request
                    exportRequest = nil
                    // Delay so the sheet dismiss animation finishes before the
                    // save panel opens — otherwise the save panel can land
                    // behind the closing sheet on some systems.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        runSavePanel(for: pending)
                    }
                }
            )
        }
    }

    private struct ExportRequest: Identifiable {
        let id = UUID()
        let contact: Contact
        let messages: [ChatMessage]
    }

    @ViewBuilder
    private var sidebarContent: some View {
        Group {
            if database.databasePath == nil {
                welcomeView
            } else {
                contactList
            }
        }
        .navigationTitle("Contacts")
        .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
        .toolbar {
            if database.databasePath != nil {
                Button("Browse…", systemImage: "folder") {
                    openDatabase()
                }
                .help("Choose a different database file")
            }
        }
    }

    private var welcomeView: some View {
        VStack(spacing: 14) {
            Image(systemName: "message.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.blue)
            Text("Message Extract")
                .font(.title2.bold())
            Text("Connect to your Messages database to see your conversations.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                database.tryOpenDefault(silent: false)
            } label: {
                Label("Connect", systemImage: "link")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("Reads ~/Library/Messages/chat.db")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Divider().padding(.vertical, 4)

            Button("Browse for a file…") { openDatabase() }
                .buttonStyle(.link)

            Text("If Connect fails, grant Full Disk Access in\nSystem Settings → Privacy & Security.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var contactList: some View {
        VStack(spacing: 0) {
            connectedBanner
            SearchField(text: $searchText, placeholder: "Search by name or number")
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            Divider()
            List(filteredContacts, selection: $selectedContact) { contact in
                ContactRow(contact: contact)
                    .tag(contact)
            }
            .overlay {
                if database.isLoading {
                    ProgressView("Loading…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial)
                } else if filteredContacts.isEmpty && !searchText.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
        }
    }

    private var connectedBanner: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(.green)
                .frame(width: 7, height: 7)
            Text("Connected to")
                .foregroundStyle(.secondary)
            Text(connectedFilename)
                .fontWeight(.medium)
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }

    private var connectedFilename: String {
        guard let path = database.databasePath else { return "" }
        return (path as NSString).lastPathComponent
    }

    @ViewBuilder
    private var detailContent: some View {
        if let contact = selectedContact {
            MessageListView(
                contact: contact,
                messages: filteredMessages,
                allMessages: messages,
                directionFilter: $directionFilter,
                isLoading: isLoadingMessages,
                onExport: { msgs in exportConversation(contact: contact, messages: msgs) }
            )
        } else {
            ContentUnavailableView(
                "No Conversation Selected",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Choose a contact from the sidebar")
            )
        }
    }

    /// Two-stage load. Stage 1 pulls the last `recentMessageWindow` rows so
    /// the conversation paints quickly; stage 2 fills in the full history
    /// off the main thread. We guard stage 2 against the user switching
    /// contacts mid-flight so we never clobber the wrong thread's messages.
    private static let recentMessageWindow = 500

    private func loadMessages(for contact: Contact?) {
        guard let contact else {
            messages = []
            return
        }
        isLoadingMessages = true
        DispatchQueue.global(qos: .userInitiated).async {
            let recent = database.loadMessages(for: contact, limit: Self.recentMessageWindow)
            DispatchQueue.main.async {
                guard selectedContact == contact else { return }
                messages = recent
                isLoadingMessages = false
            }

            // Stage 2: always pull the full history. We can't reliably skip
            // this based on `recent.count` because reaction rows are
            // collapsed during post-processing, so a fully-covered
            // conversation can still report fewer messages than the raw
            // row limit. The duplicate query is cheap.
            let full = database.loadMessages(for: contact)
            DispatchQueue.main.async {
                guard selectedContact == contact else { return }
                if full.count != recent.count {
                    messages = full
                }
            }
        }
    }

    private func openDatabase() {
        let panel = NSOpenPanel()
        panel.title = "Select chat.db"
        panel.message = "Navigate to ~/Library/Messages/ and select chat.db"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            selectedContact = nil
            messages = []
            database.openDatabase(at: url.path)
        }
    }

    private func exportConversation(contact: Contact, messages: [ChatMessage]) {
        guard !messages.isEmpty else { return }
        exportRequest = ExportRequest(contact: contact, messages: messages)
    }

    private func runSavePanel(for request: ExportRequest) {
        let text = database.exportText(
            contact: request.contact,
            messages: request.messages,
            options: exportOptions
        )
        let panel = NSSavePanel()
        panel.title = "Export Conversation"
        panel.nameFieldStringValue = "\(request.contact.displayName).\(exportOptions.format.fileExtension)"
        panel.allowedContentTypes = [exportOptions.format.contentType]

        if panel.runModal() == .OK, let url = panel.url {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
