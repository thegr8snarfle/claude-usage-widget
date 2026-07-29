import SwiftUI
import AppKit

@main
struct ClaudeUsageWidgetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = UsageStore()
    @StateObject private var session = SessionUsageService()

    init() {
        // Headless sanity-check mode: print a summary and exit without the UI.
        if CommandLine.arguments.contains("--dump") {
            DumpMode.run()
            exit(0)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            ContentView()
                .environmentObject(store)
                .environmentObject(session)
                .frame(width: 380)
                .onAppear {
                    store.start()
                    session.start()
                    // Opening the popover triggers an immediate fresh probe (free,
                    // and gated on an active session) so the hero is current on open.
                    Task { await session.runProbe() }
                }
        } label: {
            MenuBarLabel()
                .environmentObject(session)
                .environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Hides the Dock icon so this behaves like a proper menu-bar utility, and sets up
/// usage-limit notifications.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AlertSettings.registerDefaults()
        UsageNotifier.shared.requestAuthorization()
    }
}
