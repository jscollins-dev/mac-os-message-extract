import Foundation

/// Screenshot mode, driven by environment variables so it never activates in
/// a normal launch. `scripts/demo/screenshots.sh` sets these to render the app
/// against a synthetic database with invented contact names, so README
/// screenshots never show real people or messages.
///
/// - `MESSAGE_EXTRACT_DEMO_DB`: path to the synthetic chat.db (required).
/// - `MESSAGE_EXTRACT_DEMO_NAMES`: JSON object mapping handle → display name.
///   Replaces the Contacts lookup entirely; the real Contacts store is never read.
/// - `MESSAGE_EXTRACT_DEMO_SCENE`: which screen to show (see `Scene`).
/// - `MESSAGE_EXTRACT_DEMO_CONVERSATION`: display name to preselect.
/// - `MESSAGE_EXTRACT_DEMO_SEARCH`: query to type into the conversation search.
struct DemoMode {
    enum Scene: String {
        case welcome = "onboarding-welcome"
        case fullDisk = "onboarding-fulldisk"
        case contacts = "onboarding-contacts"
        case contactsGranted = "onboarding-contacts-granted"
        case tutorial0 = "onboarding-tutorial-0"
        case tutorial1 = "onboarding-tutorial-1"
        case tutorial2 = "onboarding-tutorial-2"
        case main
        case export
    }

    let databasePath: String
    let names: [String: String]
    let scene: Scene
    let conversation: String?
    let search: String?

    static let current: DemoMode? = {
        let env = ProcessInfo.processInfo.environment
        guard let db = env["MESSAGE_EXTRACT_DEMO_DB"], !db.isEmpty else { return nil }
        var names: [String: String] = [:]
        if let path = env["MESSAGE_EXTRACT_DEMO_NAMES"], !path.isEmpty {
            if let data = FileManager.default.contents(atPath: path),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                names = decoded
            } else {
                FileHandle.standardError.write(Data("demo mode: cannot read names from \(path)\n".utf8))
            }
        }
        return DemoMode(
            databasePath: db,
            names: names,
            scene: Scene(rawValue: env["MESSAGE_EXTRACT_DEMO_SCENE"] ?? "") ?? .main,
            conversation: env["MESSAGE_EXTRACT_DEMO_CONVERSATION"],
            search: env["MESSAGE_EXTRACT_DEMO_SEARCH"]
        )
    }()

    var onboardingStep: OnboardingView.Step? {
        switch scene {
        case .welcome: return .welcome
        case .fullDisk: return .fullDisk
        case .contacts, .contactsGranted: return .contacts
        case .tutorial0, .tutorial1, .tutorial2: return .tutorial
        case .main, .export: return nil
        }
    }

    var tutorialIndex: Int {
        switch scene {
        case .tutorial1: return 1
        case .tutorial2: return 2
        default: return 0
        }
    }
}
