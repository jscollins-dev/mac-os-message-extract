import SwiftUI
import AppKit

struct OnboardingView: View {
    @ObservedObject var database: MessageDatabase
    let onFinish: () -> Void

    @State private var step: Step = DemoMode.current?.onboardingStep ?? .welcome
    @State private var fdaGranted = false
    @State private var isCheckingFDA = false
    @State private var contactsStatus: ContactsStatus =
        DemoMode.current?.scene == .contactsGranted
            ? .granted(count: Set(DemoMode.current?.names.values.map { $0 } ?? []).count)
            : .unknown
    @State private var tutorialIndex = DemoMode.current?.tutorialIndex ?? 0
    @State private var heroWiggle = false

    enum Step: Int, CaseIterable {
        case welcome, fullDisk, contacts, tutorial

        var index: Int { rawValue }
        static var total: Int { allCases.count }
    }

    enum ContactsStatus {
        case unknown, requesting, granted(count: Int), denied
    }

    var body: some View {
        ZStack {
            backgroundGradient
            VStack(spacing: 0) {
                progressPill
                    .padding(.top, 28)
                    .padding(.bottom, 8)

                ZStack {
                    switch step {
                    case .welcome:   welcomeStep
                    case .fullDisk:  fullDiskStep
                    case .contacts:  contactsStep
                    case .tutorial:  tutorialStep
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(stepTransition)

                footerControls
                    .padding(.horizontal, 32)
                    .padding(.bottom, 28)
            }
        }
        .frame(minWidth: 620, minHeight: 520)
        .onAppear { recheckFDA() }
    }

    // MARK: Background + progress

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                Color.blue.opacity(0.18),
                Color.purple.opacity(0.12),
                Color(nsColor: .windowBackgroundColor)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var progressPill: some View {
        HStack(spacing: 8) {
            ForEach(Step.allCases, id: \.self) { s in
                Capsule()
                    .fill(s.index <= step.index ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(width: s == step ? 28 : 14, height: 6)
                    .animation(.spring(response: 0.4, dampingFraction: 0.7), value: step)
            }
        }
    }

    private var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }

    // MARK: Step 1 — Welcome

    private var welcomeStep: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            heroIcon("message.circle.fill", color: .blue, effect: .bounce)
            Text("Welcome to Message Extract")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("Browse, search, and export your Messages history.\nLet's get you set up in two quick steps.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
    }

    // MARK: Step 2 — Full Disk Access

    private var fullDiskStep: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            heroIcon(fdaGranted ? "checkmark.circle.fill" : "lock.shield.fill",
                     color: fdaGranted ? .green : .orange,
                     effect: fdaGranted ? .bounce : .pulse)

            Text(fdaGranted ? "Full Disk Access Granted" : "Step 1: Full Disk Access")
                .font(.title.bold())
                .multilineTextAlignment(.center)

            if fdaGranted {
                Text("Message Extract can read your Messages database.\nNow let's connect your contacts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text("macOS requires Full Disk Access to read the Messages database.\nThis is the only way — it must be granted manually in System Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        openFullDiskAccessSettings()
                    } label: {
                        Label("Open Settings", systemImage: "gearshape.fill")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        revealInFinder()
                    } label: {
                        Label("Reveal App in Finder", systemImage: "folder")
                            .frame(minWidth: 140)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 6)

                if isCheckingFDA {
                    ProgressView().scaleEffect(0.8)
                        .padding(.top, 4)
                }
                Text("Drag **Message Extract** into the Full Disk Access list, or flip its switch on.\nThen click below to continue.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
    }

    // MARK: Step 3 — Contacts

    private var contactsStep: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)

            switch contactsStatus {
            case .granted(let count):
                heroIcon("person.2.circle.fill", color: .green, effect: .bounce)
                Text("Contacts Connected")
                    .font(.title.bold())
                Text("We matched **\(count)** of your contacts to their phone numbers and emails.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .denied:
                heroIcon("person.2.slash", color: .orange, effect: .pulse)
                Text("Contacts Skipped")
                    .font(.title.bold())
                Text("That's fine — we'll show raw phone numbers and emails instead.\nYou can grant access later in System Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            case .requesting:
                heroIcon("person.2.circle.fill", color: .blue, effect: .pulse)
                Text("Asking for Contacts…")
                    .font(.title.bold())
                ProgressView()
                    .padding(.top, 6)
            case .unknown:
                heroIcon("person.2.circle.fill", color: .blue, effect: .bounce)
                Text("Step 2: Your Contacts")
                    .font(.title.bold())
                Text("Match phone numbers and emails to names from your Contacts.\nOptional, but makes the sidebar much friendlier.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    requestContacts()
                } label: {
                    Label("Allow Contacts", systemImage: "person.crop.circle.badge.checkmark")
                        .frame(minWidth: 180)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 6)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
    }

    // MARK: Step 4 — Tutorial

    private var tutorialStep: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            // A plain switch: on macOS a TabView draws an empty tab bar here.
            ZStack {
                switch tutorialIndex {
                case 0:
                    tutorialCard(
                        icon: "magnifyingglass",
                        title: "Search Anywhere",
                        body: "Use the sidebar search to find a person, or search inside an open conversation to find a specific message."
                    )
                case 1:
                    tutorialCard(
                        icon: "arrow.up.right.circle.fill",
                        title: "Jump to Context",
                        body: "Tap any message in search results to jump straight to that moment in the full conversation."
                    )
                default:
                    tutorialCard(
                        icon: "checklist",
                        title: "Select & Export",
                        body: "Click **Select Range**, pick a start and end message, then export just that stretch as plain text or Markdown."
                    )
                }
            }
            .frame(maxHeight: 300)

            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(i == tutorialIndex ? Color.accentColor : Color.secondary.opacity(0.3))
                        .frame(width: 7, height: 7)
                        .animation(.spring(response: 0.3), value: tutorialIndex)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
    }

    private func tutorialCard(icon: String, title: String, body: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 54))
                .foregroundStyle(Color.accentColor)
                .symbolEffect(.bounce, value: tutorialIndex)
            Text(title)
                .font(.title2.bold())
            Text(.init(body))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
                .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
        )
    }

    // MARK: Footer controls

    private var footerControls: some View {
        HStack {
            if step != .welcome && step != .tutorial {
                Button("Back") { goBack() }
                    .buttonStyle(.bordered)
            } else if step == .tutorial && tutorialIndex > 0 {
                Button("Back") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        tutorialIndex -= 1
                    }
                }
                .buttonStyle(.bordered)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }

            Spacer()

            primaryButton
        }
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case .welcome:
            Button {
                advance(to: .fullDisk)
            } label: {
                Label("Let's Go", systemImage: "arrow.right")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

        case .fullDisk:
            if fdaGranted {
                Button {
                    advance(to: .contacts)
                } label: {
                    Label("Continue", systemImage: "arrow.right")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button {
                    recheckFDA(animated: true)
                } label: {
                    Label("I've Granted Access", systemImage: "checkmark")
                        .frame(minWidth: 170)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

        case .contacts:
            Button {
                advance(to: .tutorial)
            } label: {
                Label(contactsStatus.isDecided ? "Continue" : "Skip for Now",
                      systemImage: "arrow.right")
                    .frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

        case .tutorial:
            if tutorialIndex < 2 {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        tutorialIndex += 1
                    }
                } label: {
                    Label("Next", systemImage: "arrow.right")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button {
                    onFinish()
                } label: {
                    Label("Start Using", systemImage: "sparkles")
                        .frame(minWidth: 140)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    // MARK: Hero icon

    private func heroIcon(
        _ name: String,
        color: Color,
        effect: HeroEffect
    ) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.15))
                .frame(width: 140, height: 140)
                .scaleEffect(heroWiggle ? 1.04 : 1.0)
                .animation(
                    .easeInOut(duration: 1.8).repeatForever(autoreverses: true),
                    value: heroWiggle
                )
            Image(systemName: name)
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(color)
                .modifier(HeroEffectModifier(effect: effect))
        }
        .onAppear { heroWiggle = true }
    }

    enum HeroEffect {
        case bounce, pulse
    }

    // MARK: Actions

    private func advance(to next: Step) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
            step = next
        }
    }

    private func goBack() {
        let previous = Step(rawValue: max(0, step.index - 1)) ?? .welcome
        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
            step = previous
        }
    }

    private func recheckFDA(animated: Bool = false) {
        if animated {
            isCheckingFDA = true
        }
        // Screenshot mode shows the not-yet-granted Full Disk Access step.
        let granted = DemoMode.current.map { $0.scene != .fullDisk }
            ?? MessageDatabase.canReallyRead(MessageDatabase.defaultChatDBPath)

        let work = {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
                fdaGranted = granted
                isCheckingFDA = false
            }
        }

        if animated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        } else {
            work()
        }
    }


    private func requestContacts() {
        contactsStatus = .requesting
        database.requestContactsAccess { granted, count in
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
                contactsStatus = granted ? .granted(count: count) : .denied
            }
        }
    }

    private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func revealInFinder() {
        let url = Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

private extension OnboardingView.ContactsStatus {
    var isDecided: Bool {
        switch self {
        case .granted, .denied: return true
        default: return false
        }
    }
}

/// Applies the right SwiftUI symbol effect based on the hero state.
private struct HeroEffectModifier: ViewModifier {
    let effect: OnboardingView.HeroEffect
    @State private var trigger = 0

    func body(content: Content) -> some View {
        Group {
            switch effect {
            case .bounce:
                content.symbolEffect(.bounce, value: trigger)
            case .pulse:
                content.symbolEffect(.pulse, options: .repeating)
            }
        }
        .onAppear {
            trigger += 1
        }
    }
}
