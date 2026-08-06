import Foundation

/// Identity of this app, resolved once.
enum AppInfo {
    /// The bundle identifier, used to namespace this app's files under the user's
    /// Library. `Bundle.main.bundleIdentifier` is nil for a bare `swift run` binary
    /// (no bundle), so fall back to the literal id that `scripts/bundle-app.sh`
    /// writes into `CFBundleIdentifier` — keep the two in sync.
    static let bundleID: String =
        Bundle.main.bundleIdentifier ?? "dev.local.claude-usage-widget"
}
