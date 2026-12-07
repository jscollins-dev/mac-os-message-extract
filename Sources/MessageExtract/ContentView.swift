import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @StateObject private var database = MessageDatabase()
    @State private var selectedContact: Contact?
    @State private var searchText = ""
    @State private var directionFilter = DirectionFilter.all

    @State private var messagePages: [[ChatMessage]] = []
    @State private var messages: [ChatMessage] = []
    @State private var hasOlder = false
    @State private var hasNewer = false
    @State private var isNewestWindow = false
    @State private var messageCount = 0
    @State private var isLoadingMessages = false
    @State private var range: MessageRange?
    @State private var rangeCount = 0

    @State private var searchResults: [ChatMessage] = []
    @State private var searchContinuation: MessageCursor?
    @State private var searchHasMore = false
    @State private var searchResultCount = 0
    @State private var activeSearchQuery = ""
    @State private var isSearchLoading = false

    @State private var windowTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var countTask: Task<Void, Never>?
    @State private var requestToken: UInt64 = 0
    @State private var searchToken: UInt64 = 0
    @State private var pagingInFlight = false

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

    var body: some View {
        NavigationSplitView {
            sidebarContent
        } detail: {
            detailContent
        }
        .onAppear {
            if let demo = DemoMode.current {
                if demo.onboardingStep != nil {
                    showOnboarding = true
                } else {
                    database.openDatabase(at: demo.databasePath)
                }
                return
            }
            if !hasCompletedOnboarding {
                showOnboarding = true
            } else if database.databasePath == nil {
                database.tryOpenDefault(silent: true)
            }
        }
        .sheet(isPresented: $showOnboarding) {
            OnboardingView(database: database) {
                if DemoMode.current == nil { hasCompletedOnboarding = true }
                showOnboarding = false
                if database.databasePath == nil {
                    database.tryOpenDefault(silent: true)
                }
            }
        }
        .onChange(of: selectedContact) { _, contact in
            loadNewestWindow(for: contact)
        }
        .onChange(of: database.contacts) { _, contacts in
            guard let name = DemoMode.current?.conversation, selectedContact == nil else { return }
            selectedContact = contacts.first { $0.displayName == name }
        }
        .onChange(of: messageCount) { _, count in
            guard DemoMode.current?.scene == .export, count > 0,
                  exportRequest == nil, let contact = selectedContact else { return }
            exportConversation(
                contact: contact,
                selection: ExportSelection(filter: directionFilter, scope: .fullConversation),
                count: count
            )
        }
        .alert("Error", isPresented: .constant(database.error != nil)) {
            Button("OK") { database.error = nil }
        } message: {
            Text(database.error ?? "")
        }
        .sheet(item: $exportRequest) { request in
            ExportOptionsSheet(
                options: $exportOptions,
                messageCount: request.messageCount,
                onCancel: { exportRequest = nil },
                onConfirm: {
                    let pending = request
                    exportRequest = nil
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
        let selection: ExportSelection
        let messageCount: Int
        let generation: UInt64
    }

    @ViewBuilder
    private var sidebarContent: some View {
        Group {
            if database.databasePath == nil { welcomeView } else { contactList }
        }
        .navigationTitle("Contacts")
        .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
        .toolbar {
            if database.databasePath != nil {
                Button("Browse…", systemImage: "folder") { openDatabase() }
                    .help("Choose a different database file")
            }
        }
    }

    private var welcomeView: some View {
        VStack(spacing: 14) {
            Image(systemName: "message.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.blue)
            Text("Message Extract").font(.title2.bold())
            Text("Connect to your Messages database to see your conversations.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button { database.tryOpenDefault(silent: false) } label: {
                Label("Connect", systemImage: "link").frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Text("Reads ~/Library/Messages/chat.db")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Divider().padding(.vertical, 4)
            Button("Browse for a file…") { openDatabase() }.buttonStyle(.link)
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
                ContactRow(contact: contact).tag(contact)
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
            Circle().fill(.green).frame(width: 7, height: 7)
            Text("Connected to").foregroundStyle(.secondary)
            Text(connectedFilename).fontWeight(.medium)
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
                messages: messages,
                hasOlder: hasOlder,
                hasNewer: hasNewer,
                isNewestWindow: isNewestWindow,
                messageCount: messageCount,
                searchResults: searchResults,
                searchResultCount: searchResultCount,
                searchHasMore: searchHasMore,
                isSearchLoading: isSearchLoading,
                rangeCount: rangeCount,
                directionFilter: $directionFilter,
                isLoading: isLoadingMessages,
                onLoadOlder: loadOlderPage,
                onLoadNewer: loadNewerPage,
                onJumpToNewest: jumpToNewest,
                onSearchQueryChanged: searchConversation,
                onContinueSearch: continueSearch,
                onSearchResult: jumpToSearchResult,
                onRangeChanged: updateRange,
                onFilterChanged: filterChanged,
                onExport: { selection, count in
                    exportConversation(contact: contact, selection: selection, count: count)
                }
            )
        } else {
            ContentUnavailableView(
                "No Conversation Selected",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Choose a contact from the sidebar")
            )
        }
    }

    private func loadNewestWindow(for contact: Contact?) {
        cancelWindowWork()
        clearWindowState()
        guard let contact else { return }

        isLoadingMessages = true
        requestToken &+= 1
        let token = requestToken
        let generation = database.databaseGeneration
        windowTask = Task { @MainActor in
            do {
                let window = try await database.loadNewestWindow(
                    for: contact,
                    filter: directionFilter,
                    pageSize: database.pageSize,
                    generation: generation
                )
                guard token == requestToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                messagePages = [window.messages]
                hasOlder = window.hasOlder
                hasNewer = window.hasNewer
                isNewestWindow = true
                refreshMessages()
                isLoadingMessages = false
                pagingInFlight = false
                loadMessageCount(for: contact, generation: generation)
            } catch is CancellationError {
                guard token == requestToken else { return }
                isLoadingMessages = false
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                guard token == requestToken else { return }
                isLoadingMessages = false
            } catch {
                guard token == requestToken else { return }
                isLoadingMessages = false
                database.error = error.localizedDescription
            }
        }
    }

    private func loadOlderPage() -> Bool {
        guard !pagingInFlight, hasOlder, let contact = selectedContact,
              let cursor = messages.first?.cursor else { return false }
        pagingInFlight = true
        requestToken &+= 1
        let token = requestToken
        let generation = database.databaseGeneration
        windowTask?.cancel()
        windowTask = Task { @MainActor in
            defer { pagingInFlight = false }
            do {
                let window = try await database.loadOlderWindow(
                    for: contact,
                    before: cursor,
                    filter: directionFilter,
                    pageSize: database.pageSize,
                    generation: generation
                )
                guard token == requestToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                messagePages.insert(window.messages, at: 0)
                trimPages(evictingNewer: true)
                hasOlder = window.hasOlder
                hasNewer = !messages.isEmpty || window.hasNewer
                isNewestWindow = false
                refreshMessages()
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                return
            } catch {
                database.error = error.localizedDescription
            }
        }
        return true
    }

    private func loadNewerPage() -> Bool {
        guard !pagingInFlight, hasNewer, let contact = selectedContact,
              let cursor = messages.last?.cursor else { return false }
        pagingInFlight = true
        requestToken &+= 1
        let token = requestToken
        let generation = database.databaseGeneration
        windowTask?.cancel()
        windowTask = Task { @MainActor in
            defer { pagingInFlight = false }
            do {
                let window = try await database.loadNewerWindow(
                    for: contact,
                    after: cursor,
                    filter: directionFilter,
                    pageSize: database.pageSize,
                    generation: generation
                )
                guard token == requestToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                messagePages.append(window.messages)
                trimPages(evictingNewer: false)
                hasOlder = !messages.isEmpty || window.hasOlder
                hasNewer = window.hasNewer
                isNewestWindow = !window.hasNewer
                refreshMessages()
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                return
            } catch {
                database.error = error.localizedDescription
            }
        }
        return true
    }

    private func loadAround(_ cursor: MessageCursor, for contact: Contact) {
        cancelWindowWork()
        searchToken &+= 1
        requestToken &+= 1
        let token = requestToken
        let generation = database.databaseGeneration
        isLoadingMessages = true
        messagePages = []
        messages = []
        hasOlder = false
        hasNewer = false
        windowTask = Task { @MainActor in
            do {
                let window = try await database.loadWindow(
                    around: cursor,
                    for: contact,
                    filter: directionFilter,
                    pageSize: database.pageSize,
                    generation: generation
                )
                guard token == requestToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                messagePages = [window.messages]
                hasOlder = window.hasOlder
                hasNewer = window.hasNewer
                isNewestWindow = !window.hasNewer
                refreshMessages()
                isLoadingMessages = false
                loadMessageCount(for: contact, generation: generation)
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                isLoadingMessages = false
                return
            } catch {
                isLoadingMessages = false
                database.error = error.localizedDescription
            }
        }
    }

    private func refreshMessages() {
        messages = messagePages.flatMap { $0 }
    }

    private func trimPages(evictingNewer: Bool) {
        while messagePages.count > 5 || messagePages.reduce(0, { $0 + $1.count }) > 2_000 {
            if evictingNewer { _ = messagePages.popLast() }
            else { _ = messagePages.removeFirst() }
        }
        refreshMessages()
    }

    private func clearWindowState() {
        searchToken &+= 1
        isLoadingMessages = false
        messagePages = []
        messages = []
        hasOlder = false
        hasNewer = false
        isNewestWindow = false
        messageCount = 0
        range = nil
        rangeCount = 0
        searchResults = []
        searchContinuation = nil
        searchHasMore = false
        searchResultCount = 0
        activeSearchQuery = ""
        isSearchLoading = false
        pagingInFlight = false
    }

    private func cancelWindowWork() {
        windowTask?.cancel()
        searchTask?.cancel()
        countTask?.cancel()
    }

    private func loadMessageCount(for contact: Contact, generation: UInt64) {
        countTask?.cancel()
        let filter = directionFilter
        countTask = Task { @MainActor in
            do {
                let count = try await database.countMessages(
                    for: contact,
                    filter: filter,
                    generation: generation
                )
                guard selectedContact?.id == contact.id,
                      directionFilter == filter,
                      generation == database.databaseGeneration else { return }
                messageCount = count
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                return
            } catch {
                database.error = error.localizedDescription
            }
        }
    }

    private func filterChanged(_ filter: DirectionFilter) {
        range = nil
        rangeCount = 0
        searchResults = []
        searchContinuation = nil
        searchHasMore = false
        searchResultCount = 0
        activeSearchQuery = ""
        searchTask?.cancel()
        if let contact = selectedContact { loadNewestWindow(for: contact) }
    }

    private func searchConversation(_ query: String) {
        searchTask?.cancel()
        searchToken &+= 1
        let token = searchToken
        activeSearchQuery = query
        searchResults = []
        searchContinuation = nil
        searchHasMore = false
        searchResultCount = 0
        guard !query.isEmpty, let contact = selectedContact else {
            isSearchLoading = false
            return
        }

        isSearchLoading = true
        let generation = database.databaseGeneration
        let selection = ExportSelection(filter: directionFilter, scope: .searchResults(query: query))
        searchTask = Task { @MainActor in
            do {
                async let window = database.search(
                    for: contact,
                    query: query,
                    after: nil,
                    filter: directionFilter,
                    generation: generation
                )
                async let count = database.count(for: contact, selection: selection, generation: generation)
                let (resultWindow, resultCount) = try await (window, count)
                guard token == searchToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                searchResults = resultWindow.messages
                searchContinuation = resultWindow.continuationCursor
                searchHasMore = resultWindow.hasMore
                searchResultCount = resultCount
                isSearchLoading = false
            } catch is CancellationError {
                guard token == searchToken else { return }
                isSearchLoading = false
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                guard token == searchToken else { return }
                isSearchLoading = false
                return
            } catch {
                guard token == searchToken else { return }
                isSearchLoading = false
                database.error = error.localizedDescription
            }
        }
    }

    private func continueSearch() {
        guard !isSearchLoading, searchHasMore, let cursor = searchContinuation,
              let contact = selectedContact, !activeSearchQuery.isEmpty else { return }
        searchTask?.cancel()
        searchToken &+= 1
        let token = searchToken
        let generation = database.databaseGeneration
        let query = activeSearchQuery
        isSearchLoading = true
        searchTask = Task { @MainActor in
            do {
                let resultWindow = try await database.search(
                    for: contact,
                    query: query,
                    after: cursor,
                    filter: directionFilter,
                    generation: generation
                )
                guard token == searchToken,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                searchResults = resultWindow.messages
                searchContinuation = resultWindow.continuationCursor
                searchHasMore = resultWindow.hasMore
                isSearchLoading = false
            } catch is CancellationError {
                guard token == searchToken else { return }
                isSearchLoading = false
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                guard token == searchToken else { return }
                isSearchLoading = false
                return
            } catch {
                isSearchLoading = false
                database.error = error.localizedDescription
            }
        }
    }

    private func jumpToSearchResult(_ message: ChatMessage) {
        searchTask?.cancel()
        searchToken &+= 1
        searchResults = []
        searchContinuation = nil
        searchHasMore = false
        searchResultCount = 0
        activeSearchQuery = ""
        guard let contact = selectedContact else { return }
        loadAround(message.cursor, for: contact)
    }

    private func updateRange(_ newRange: MessageRange?) {
        range = newRange
        rangeCount = 0
        guard let newRange, let contact = selectedContact else { return }
        let generation = database.databaseGeneration
        countTask?.cancel()
        countTask = Task { @MainActor in
            do {
                let selection = ExportSelection(filter: directionFilter, scope: .range(newRange))
                let count = try await database.count(for: contact, selection: selection, generation: generation)
                guard self.range == newRange,
                      selectedContact?.id == contact.id,
                      generation == database.databaseGeneration else { return }
                rangeCount = count
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                return
            } catch {
                database.error = error.localizedDescription
            }
        }
    }

    private func jumpToNewest() {
        guard !isNewestWindow, let contact = selectedContact else { return }
        loadNewestWindow(for: contact)
    }

    private func exportConversation(contact: Contact, selection: ExportSelection, count: Int) {
        guard count > 0 else { return }
        exportRequest = ExportRequest(
            contact: contact,
            selection: selection,
            messageCount: count,
            generation: database.databaseGeneration
        )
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
            cancelWindowWork()
            database.openDatabase(at: url.path)
        }
    }

    private func runSavePanel(for request: ExportRequest) {
        let panel = NSSavePanel()
        panel.title = "Export Conversation"
        panel.nameFieldStringValue = "\(request.contact.displayName).\(exportOptions.format.fileExtension)"
        panel.allowedContentTypes = [exportOptions.format.contentType]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let options = exportOptions
        Task { @MainActor in
            do {
                _ = try await database.export(
                    selection: request.selection,
                    for: request.contact,
                    options: options,
                    to: url,
                    generation: request.generation
                )
            } catch is CancellationError {
                return
            } catch let error as MessageRepositoryError where error == .staleGeneration {
                return
            } catch {
                database.error = error.localizedDescription
            }
        }
    }
}
