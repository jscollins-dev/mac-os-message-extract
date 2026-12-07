import SwiftUI
import AppKit

@main
struct MessageExtractApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1100, height: 720)
        .defaultPosition(.center)
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let targetWidth: CGFloat = 1100
    private let targetHeight: CGFloat = 720

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Copies of the Messages database left by a crash or force quit.
        MessageRepository.removeAllCopies()

        // Scrub any persisted NSWindow frame/autosave entries — those are
        // the real reason SwiftUI's .defaultSize is ignored on relaunch.
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("NSWindow Frame") {
            defaults.removeObject(forKey: key)
        }

        // Force the frame on several upcoming runloops, because SwiftUI
        // occasionally reapplies layout changes after our initial set.
        for delay in [0.0, 0.05, 0.15, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.applyTargetFrame()
            }
        }
    }

    private func applyTargetFrame() {
        guard let window = NSApp.windows.first else { return }
        window.setFrameAutosaveName("")

        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first!
        let visible = screen.visibleFrame

        let w = min(targetWidth, visible.width - 40)
        let h = min(targetHeight, visible.height - 40)
        let origin = NSPoint(
            x: visible.midX - w / 2,
            y: visible.midY - h / 2
        )
        let frame = NSRect(origin: origin, size: NSSize(width: w, height: h))
        window.setFrame(frame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        MessageRepository.removeAllCopies()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
