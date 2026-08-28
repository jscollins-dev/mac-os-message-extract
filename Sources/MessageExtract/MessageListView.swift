import SwiftUI

struct MessageListView: View {
    let contact: Contact
    let messages: [ChatMessage]
    let allMessages: [ChatMessage]
    @Binding var directionFilter: DirectionFilter
    let isLoading: Bool
    let onExport: ([ChatMessage]) -> Void

    @State private var searchText = ""
    @State private var activeQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var computeTask: Task<Void, Never>?
    @State private var scrollTargetID: Int?
    @State private var highlightedID: Int?
    @State private var isJumping = false

    // Range-select mode
    @State private var isSelectMode = false
    @State private var rangeFromID: Int?
    @State private var rangeToID: Int?

    @State private var displayedMessages: [ChatMessage] = []
    @State private var groupedMessages: [DayGroup] = []
    /// Toggled by a sentinel at the bottom of the list via onAppear/onDisappear.
    /// We deliberately avoid `.scrollPosition(id:)` here — that binding fires
    /// on every scroll frame and re-runs the entire body, which on a multi-
    /// thousand-message conversation produces the rainbow-spinner stalls
    /// the user reported.
    @State private var isAtBottom = true
    /// Tracks whether we've performed the one-shot scroll-to-bottom for the
    /// current conversation. Resets when the contact changes.
    @State private var didInitialScroll = false

    var body: some View {
        VStack(spacing: 0) {
            conversationHeader
            Divider()
            toolbar
            Divider()
            messageArea
            // Always present in the hierarchy — collapses to zero height
            // when not active. An if/else here would change the parent
            // VStack's structural identity and force the LazyVStack above
            // to fully re-render, which made the first Select-Range click
            // feel laggy on big conversations.
            VStack(spacing: 0) {
                if isSelectMode {
                    Divider()
                    selectionBar
                }
            }
        }
        .onChange(of: searchText) { _, newValue in
            debounceTask?.cancel()
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { activeQuery = newValue }
            }
        }
        .onChange(of: contact) { _, _ in
            searchText = ""
            activeQuery = ""
            resetSelection()
            isSelectMode = false
            isAtBottom = true
            didInitialScroll = false
        }
        .onChange(of: activeQuery) { _, _ in recomputeDisplay() }
        .onChange(of: messages.count) { _, _ in recomputeDisplay() }
        .onAppear { recomputeDisplay() }
    }

    // MARK: Conversation header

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

    // MARK: Toolbar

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
                    onExport(exportMessages)
                }
                .buttonStyle(.bordered)
                .disabled(exportMessages.isEmpty)
            }

            SearchField(text: $searchText, placeholder: "Search in conversation")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var messageCountLabel: String {
        if activeQuery.isEmpty {
            return "\(messages.count) messages"
        }
        return "\(displayedMessages.count) of \(messages.count)"
    }

    // MARK: Message Area

    @ViewBuilder
    private var messageArea: some View {
        if isLoading {
            ProgressView("Loading messages…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if allMessages.isEmpty {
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
        // Resolve range bounds once per body pass — the old per-row lookup
        // was O(n) scans × n rows, which stalled large conversations.
        let bounds = rangeBounds()
        let lastID = displayedMessages.last?.id
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groupedMessages) { group in
                            dateHeader(group.label)
                            ForEach(group.messages) { msg in
                                MessageRow(
                                    message: msg,
                                    contactName: contact.displayName,
                                    isTappable: rowIsTappable,
                                    isJumpHighlight: highlightedID == msg.id,
                                    isInRange: bounds.map { msg.date >= $0.0 && msg.date <= $0.1 } ?? false,
                                    isRangeAnchor: msg.id == rangeFromID || msg.id == rangeToID,
                                    onTap: rowTapHandler(for: msg, proxy: proxy)
                                )
                                .id(msg.id)
                            }
                        }
                        // Tail sentinel — fires only when the last row enters
                        // or leaves the viewport, so we get a clean "is the
                        // user near the bottom" signal without the per-frame
                        // body re-evaluation that .scrollPosition causes.
                        Color.clear
                            .frame(height: 1)
                            .onAppear { isAtBottom = true }
                            .onDisappear { isAtBottom = false }
                    }
                    .padding(.vertical, 8)
                }
                .onChange(of: groupedMessages.count) { oldCount, newCount in
                    guard newCount > 0,
                          scrollTargetID == nil,
                          activeQuery.isEmpty,
                          let last = displayedMessages.last
                    else { return }

                    if !didInitialScroll {
                        // First content render for this conversation.
                        proxy.scrollTo(last.id, anchor: .bottom)
                        didInitialScroll = true
                        return
                    }

                    // Stage-2 fill: when older history is prepended, the
                    // ScrollView's content offset would otherwise leave the
                    // user mid-history. Re-pin to the tail if they were
                    // already at the bottom (the common case right after
                    // initial load).
                    if isAtBottom, newCount > oldCount {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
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
            if let id = targetID {
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(
                    Circle()
                        .fill(.regularMaterial)
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                )
        }
        .buttonStyle(.plain)
        .help("Jump to most recent")
    }

    /// Performs a jump to a message: waits for the full conversation to
    /// rebuild, then scrollTo's multiple times at increasing delays so
    /// LazyVStack has room to realize the target row.
    @MainActor
    private func performJump(to target: Int, proxy: ScrollViewProxy) async {
        // Wait until the full conversation has been rebuilt and the target
        // row is in the displayed set. Up to 3 seconds.
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if activeQuery.isEmpty,
               displayedMessages.count == messages.count,
               displayedMessages.contains(where: { $0.id == target }) {
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        // One runloop for layout to settle.
        try? await Task.sleep(nanoseconds: 60_000_000)

        // Scroll several times. The first call may undershoot because
        // LazyVStack hasn't realized intermediate rows; each retry lets
        // it catch up.
        for _ in 0..<3 {
            proxy.scrollTo(target, anchor: .center)
            try? await Task.sleep(nanoseconds: 110_000_000)
        }

        withAnimation(.easeInOut(duration: 0.2)) {
            isJumping = false
        }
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

    // MARK: Selection bar

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "checklist")
                .foregroundStyle(.secondary)
            Text(selectionSummary)
                .font(.callout)
            Spacer()
            Button("Clear") { resetSelection() }
                .buttonStyle(.bordered)
                .disabled(rangeFromID == nil && rangeToID == nil)
            Button {
                onExport(rangeMessages)
            } label: {
                Label("Export Selection", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(rangeMessages.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var selectionSummary: String {
        switch (rangeFromID, rangeToID) {
        case (nil, _):
            return "Tap a message to mark the start of the range."
        case (_, nil):
            return "Tap another message to mark the end."
        default:
            return "\(rangeMessages.count) messages selected"
        }
    }

    // MARK: Tap routing

    private var rowIsTappable: Bool {
        isSelectMode || !activeQuery.isEmpty
    }

    private func rowTapHandler(for msg: ChatMessage, proxy: ScrollViewProxy) -> (() -> Void)? {
        if isSelectMode {
            return { markRangeEndpoint(msg.id) }
        }
        if !activeQuery.isEmpty {
            return { jumpTo(messageID: msg.id, proxy: proxy) }
        }
        return nil
    }

    // MARK: Range selection

    private func toggleSelectMode() {
        isSelectMode.toggle()
        if !isSelectMode { resetSelection() }
    }

    private func resetSelection() {
        rangeFromID = nil
        rangeToID = nil
    }

    private func markRangeEndpoint(_ id: Int) {
        if rangeFromID == nil {
            rangeFromID = id
            rangeToID = nil
        } else if rangeToID == nil {
            if id == rangeFromID {
                rangeFromID = nil
            } else {
                rangeToID = id
            }
        } else {
            // Both set — restart with this as the new start.
            rangeFromID = id
            rangeToID = nil
        }
    }

    /// Returns the (start, end) dates of the currently selected range, based
    /// on the two anchor messages. Anchors are resolved against `allMessages`
    /// so the range works even when the user picks endpoints from search results.
    private func rangeBounds() -> (Date, Date)? {
        guard let fromID = rangeFromID, let toID = rangeToID else { return nil }
        guard let fromMsg = allMessages.first(where: { $0.id == fromID }),
              let toMsg = allMessages.first(where: { $0.id == toID }) else { return nil }
        let lo = min(fromMsg.date, toMsg.date)
        let hi = max(fromMsg.date, toMsg.date)
        return (lo, hi)
    }

    /// Messages in the selected range, honoring the current direction filter.
    private var rangeMessages: [ChatMessage] {
        guard let (lo, hi) = rangeBounds() else { return [] }
        return allMessages.filter { msg in
            msg.date >= lo && msg.date <= hi && directionFilter.matches(msg)
        }
    }

    /// What the top-right Export button exports: the range if one is set,
    /// otherwise the currently-filtered/searched display.
    private var exportMessages: [ChatMessage] {
        if isSelectMode && !rangeMessages.isEmpty {
            return rangeMessages
        }
        return displayedMessages
    }

    // MARK: Jump

    private func jumpTo(messageID: Int, proxy: ScrollViewProxy) {
        debounceTask?.cancel()
        isJumping = true
        highlightedID = messageID
        scrollTargetID = messageID
        searchText = ""
        activeQuery = ""

        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            await MainActor.run {
                if highlightedID == messageID { highlightedID = nil }
            }
        }
    }

    // MARK: Display computation (off the main thread)

    private func recomputeDisplay() {
        computeTask?.cancel()
        let sourceMessages = messages
        let query = activeQuery

        computeTask = Task.detached(priority: .userInitiated) {
            let filtered: [ChatMessage]
            if query.isEmpty {
                filtered = sourceMessages
            } else {
                filtered = sourceMessages.filter {
                    $0.text.localizedCaseInsensitiveContains(query)
                }
            }
            if Task.isCancelled { return }

            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none

            var groups: [DayGroup] = []
            var currentKey = ""
            var currentMsgs: [ChatMessage] = []
            for msg in filtered {
                let key = formatter.string(from: msg.date)
                if key != currentKey {
                    if !currentMsgs.isEmpty {
                        groups.append(DayGroup(label: currentKey, messages: currentMsgs))
                    }
                    currentKey = key
                    currentMsgs = [msg]
                } else {
                    currentMsgs.append(msg)
                }
            }
            if !currentMsgs.isEmpty {
                groups.append(DayGroup(label: currentKey, messages: currentMsgs))
            }
            if Task.isCancelled { return }

            await MainActor.run {
                self.displayedMessages = filtered
                self.groupedMessages = groups
            }
        }
    }
}

struct DayGroup: Identifiable {
    let label: String
    let messages: [ChatMessage]
    var id: String { label }
}
