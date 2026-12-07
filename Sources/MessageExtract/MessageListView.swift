import SwiftUI

struct MessageListView: View {
    let contact: Contact
    let messages: [ChatMessage]
    let hasOlder: Bool
    let hasNewer: Bool
    let isNewestWindow: Bool
    let messageCount: Int
    let searchResults: [ChatMessage]
    let searchResultCount: Int
    let searchHasMore: Bool
    let isSearchLoading: Bool
    let rangeCount: Int
    @Binding var directionFilter: DirectionFilter
    let isLoading: Bool
    let onLoadOlder: () -> Bool
    let onLoadNewer: () -> Bool
    let onJumpToNewest: () -> Void
    let onSearchQueryChanged: (String) -> Void
    let onContinueSearch: () -> Void
    let onSearchResult: (ChatMessage) -> Void
    let onRangeChanged: (MessageRange?) -> Void
    let onFilterChanged: (DirectionFilter) -> Void
    let onExport: (ExportSelection, Int) -> Void

    @State private var searchText = DemoMode.current?.search ?? ""
    @State private var activeQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var computeTask: Task<Void, Never>?
    @State private var scrollTargetID: Int?
    @State private var highlightedID: Int?
    @State private var isJumping = false
    @State private var isSelectMode = false
    @State private var rangeFrom: MessageCursor?
    @State private var rangeTo: MessageCursor?
    @State private var displayedMessages: [ChatMessage] = []
    @State private var groupedMessages: [DayGroup] = []
    @State private var isAtBottom = true
    @State private var didInitialScroll = false
    @State private var isPaging = false
    @State private var pendingAnchorID: Int?
    @State private var pendingBottomScroll = false

    var body: some View {
        VStack(spacing: 0) {
            conversationHeader
            Divider()
            toolbar
            Divider()
            messageArea
            VStack(spacing: 0) {
                if isSelectMode {
                    Divider()
                    selectionBar
                }
            }
        }
        .onChange(of: searchText) { _, newValue in
            debounceTask?.cancel()
            debounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                activeQuery = newValue
                onSearchQueryChanged(newValue)
            }
        }
        .onChange(of: directionFilter) { _, newValue in
            resetSelection()
            isSelectMode = false
            onFilterChanged(newValue)
        }
        .onChange(of: contact) { _, _ in
            debounceTask?.cancel()
            searchText = ""
            activeQuery = ""
            resetSelection()
            isSelectMode = false
            isAtBottom = true
            didInitialScroll = false
            isPaging = false
        }
        .onChange(of: messages.count) { _, _ in
            recomputeDisplay()
            isPaging = false
        }
        .onChange(of: searchResults.count) { _, _ in recomputeDisplay() }
        .onChange(of: activeQuery) { _, _ in recomputeDisplay() }
        .onAppear {
            recomputeDisplay()
            if DemoMode.current != nil, !searchText.isEmpty {
                activeQuery = searchText
                onSearchQueryChanged(searchText)
            }
        }
    }

    private var conversationHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: contact.isGroup ? "person.3.fill" : "person.fill")
                .font(.title3)
                .foregroundStyle(contact.isGroup ? Color.purple : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.displayName)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if !contact.subtitle.isEmpty {
                    Text(contact.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var toolbar: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Show", selection: $directionFilter) {
                    ForEach(DirectionFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .disabled(isSelectMode)

                Text(messageCountLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()

                Button {
                    toggleSelectMode()
                } label: {
                    Label(isSelectMode ? "Cancel" : "Select Range",
                          systemImage: isSelectMode ? "xmark.circle" : "checklist")
                }
                .buttonStyle(.bordered)
                .help("Pick two messages to mark a range for export")

                Button("Export…", systemImage: "square.and.arrow.up") {
                    onExport(exportSelection, exportCount)
                }
                .buttonStyle(.bordered)
                .disabled(exportCount == 0)
            }

            SearchField(text: $searchText, placeholder: "Search in conversation")
            if !activeQuery.isEmpty && (searchHasMore || isSearchLoading) {
                HStack {
                    Spacer()
                    if isSearchLoading { ProgressView().controlSize(.small) }
                    Button("Load more results") { onContinueSearch() }
                        .buttonStyle(.link)
                        .disabled(isSearchLoading || !searchHasMore)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var messageCountLabel: String {
        if activeQuery.isEmpty { return "\(messageCount) messages" }
        return "\(searchResultCount) of \(messageCount)"
    }

    @ViewBuilder
    private var messageArea: some View {
        if isLoading {
            ProgressView("Loading messages…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if messages.isEmpty {
            ContentUnavailableView(
                "No Messages",
                systemImage: "bubble.left",
                description: Text("No messages found for this contact")
            )
        } else if displayedMessages.isEmpty && !activeQuery.isEmpty {
            ContentUnavailableView(
                "No Results",
                systemImage: "magnifyingglass",
                description: Text("Try a different search term")
            )
        } else {
            scrollingMessageList
        }
    }

    private var scrollingMessageList: some View {
        let bounds = rangeBounds
        let lastID = displayedMessages.last?.id
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 1)
                            .onAppear { requestOlderPage() }

                        ForEach(groupedMessages) { group in
                            dateHeader(group.label)
                            ForEach(group.messages) { message in
                                MessageRow(
                                    message: message,
                                    contactName: contact.displayName,
                                    isTappable: rowIsTappable,
                                    isJumpHighlight: highlightedID == message.id,
                                    isInRange: bounds?.contains(message.cursor) ?? false,
                                    isRangeAnchor: message.cursor == rangeFrom || message.cursor == rangeTo,
                                    onTap: rowTapHandler(for: message, proxy: proxy)
                                )
                                .id(message.id)
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .onAppear {
                                isAtBottom = true
                                requestNewerPage()
                            }
                            .onDisappear { isAtBottom = false }
                    }
                    .padding(.vertical, 8)
                }
                .onChange(of: groupedMessages.count) { oldCount, newCount in
                    guard newCount > 0, scrollTargetID == nil, activeQuery.isEmpty,
                          let last = displayedMessages.last else { return }
                    if pendingBottomScroll {
                        pendingBottomScroll = false
                        DispatchQueue.main.async {
                            proxy.scrollTo(last.id, anchor: .bottom)
                            isAtBottom = true
                        }
                    } else if let anchor = pendingAnchorID {
                        pendingAnchorID = nil
                        DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) }
                    } else if !didInitialScroll {
                        proxy.scrollTo(last.id, anchor: .bottom)
                        didInitialScroll = true
                    } else if isAtBottom, newCount > oldCount {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
                .onChange(of: messages.first?.cursor) { _, _ in
                    guard let anchor = pendingAnchorID else { return }
                    pendingAnchorID = nil
                    DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) }
                }
                .task(id: scrollTargetID) {
                    guard let target = scrollTargetID else { return }
                    await performJump(to: target, proxy: proxy)
                }

                if !isAtBottom, displayedMessages.count > 30 {
                    jumpToBottomButton(targetID: lastID, proxy: proxy)
                        .padding(.trailing, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: isAtBottom)
        }
    }

    private func jumpToBottomButton(targetID: Int?, proxy: ScrollViewProxy) -> some View {
        Button {
            if !isNewestWindow {
                pendingBottomScroll = true
                onJumpToNewest()
            }
            if let targetID {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(targetID, anchor: .bottom)
                }
            }
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.regularMaterial).shadow(color: .black.opacity(0.18), radius: 4, y: 2))
        }
        .buttonStyle(.plain)
        .help("Jump to most recent")
    }

    private func requestOlderPage() {
        guard didInitialScroll, !isPaging, activeQuery.isEmpty else { return }
        pendingAnchorID = displayedMessages.first?.id
        if onLoadOlder() { isPaging = true }
    }

    private func requestNewerPage() {
        guard didInitialScroll, !isPaging, activeQuery.isEmpty else { return }
        if onLoadNewer() { isPaging = true }
    }

    @MainActor
    private func performJump(to target: Int, proxy: ScrollViewProxy) async {
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if activeQuery.isEmpty, displayedMessages.contains(where: { $0.id == target }) { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        try? await Task.sleep(nanoseconds: 60_000_000)
        for _ in 0..<3 {
            proxy.scrollTo(target, anchor: .center)
            try? await Task.sleep(nanoseconds: 110_000_000)
        }
        withAnimation(.easeInOut(duration: 0.2)) { isJumping = false }
        scrollTargetID = nil
    }

    private func dateHeader(_ label: String) -> some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.9))
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "checklist").foregroundStyle(.secondary)
            Text(selectionSummary).font(.callout)
            Spacer()
            Button("Clear") { resetSelection() }
                .buttonStyle(.bordered)
                .disabled(rangeFrom == nil && rangeTo == nil)
            Button {
                if let range {
                    onExport(ExportSelection(filter: directionFilter, scope: .range(range)), rangeCount)
                }
            } label: {
                Label("Export Selection", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(range == nil || rangeCount == 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var selectionSummary: String {
        switch (rangeFrom, rangeTo) {
        case (nil, _): return "Tap a message to mark the start of the range."
        case (_, nil): return "Tap another message to mark the end."
        default: return "\(rangeCount) messages selected"
        }
    }

    private var rowIsTappable: Bool { isSelectMode || !activeQuery.isEmpty }

    private func rowTapHandler(for message: ChatMessage, proxy: ScrollViewProxy) -> (() -> Void)? {
        if isSelectMode { return { markRangeEndpoint(message.cursor) } }
        if !activeQuery.isEmpty {
            return {
                jumpToSearchResult(message, proxy: proxy)
            }
        }
        return nil
    }

    private func toggleSelectMode() {
        isSelectMode.toggle()
        if !isSelectMode { resetSelection() }
    }

    private func resetSelection() {
        rangeFrom = nil
        rangeTo = nil
        onRangeChanged(nil)
    }

    private func markRangeEndpoint(_ cursor: MessageCursor) {
        if rangeFrom == nil {
            rangeFrom = cursor
            rangeTo = nil
        } else if rangeTo == nil {
            if cursor == rangeFrom { rangeFrom = nil }
            else { rangeTo = cursor }
        } else {
            rangeFrom = cursor
            rangeTo = nil
        }
        if let rangeFrom, let rangeTo {
            onRangeChanged(MessageRange(rangeFrom, rangeTo))
        } else {
            onRangeChanged(nil)
        }
    }

    private var range: MessageRange? {
        guard let rangeFrom, let rangeTo else { return nil }
        return MessageRange(rangeFrom, rangeTo)
    }

    private var rangeBounds: MessageRange? { range }

    private var exportSelection: ExportSelection {
        if let range {
            return ExportSelection(filter: directionFilter, scope: .range(range))
        }
        if !activeQuery.isEmpty {
            return ExportSelection(filter: directionFilter, scope: .searchResults(query: activeQuery))
        }
        return ExportSelection(filter: directionFilter, scope: .fullConversation)
    }

    private var exportCount: Int {
        if range != nil { return rangeCount }
        if !activeQuery.isEmpty { return searchResultCount }
        return messageCount
    }

    private func jumpToSearchResult(_ message: ChatMessage, proxy: ScrollViewProxy) {
        debounceTask?.cancel()
        isJumping = true
        highlightedID = message.id
        scrollTargetID = message.id
        onSearchResult(message)
        searchText = ""
        activeQuery = ""
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if highlightedID == message.id { highlightedID = nil }
        }
    }

    private func recomputeDisplay() {
        computeTask?.cancel()
        let source = activeQuery.isEmpty ? messages : searchResults
        computeTask = Task.detached(priority: .userInitiated) {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            var groups: [DayGroup] = []
            var currentKey = ""
            var currentMessages: [ChatMessage] = []
            for message in source {
                let key = formatter.string(from: message.date)
                if key != currentKey {
                    if !currentMessages.isEmpty {
                        groups.append(DayGroup(label: currentKey, messages: currentMessages))
                    }
                    currentKey = key
                    currentMessages = [message]
                } else {
                    currentMessages.append(message)
                }
            }
            if !currentMessages.isEmpty {
                groups.append(DayGroup(label: currentKey, messages: currentMessages))
            }
            guard !Task.isCancelled else { return }
            let finishedGroups = groups
            await MainActor.run {
                self.displayedMessages = source
                self.groupedMessages = finishedGroups
            }
        }
    }
}

struct DayGroup: Identifiable, Sendable {
    let label: String
    let messages: [ChatMessage]
    var id: String { label }
}
