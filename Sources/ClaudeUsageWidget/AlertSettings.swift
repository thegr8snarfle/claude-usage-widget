import Foundation

/// UserDefaults-backed configuration for usage-limit alerts. The keys are shared
/// by the SwiftUI settings UI (`@AppStorage`) and by `SessionUsageService`, which
/// reads `UserDefaults` directly when it evaluates each snapshot.
enum AlertSettings {
    /// Tier levels offered as toggles in the UI.
    static let candidateTiers: [Int] = [70, 80, 90, 95, 100]

    enum Key {
        static let enabled = "alertsEnabled"
        static let tiersCSV = "alertTiersCSV"     // e.g. "80,95"
        static let session = "alertSession"
        static let weekly = "alertWeekly"
        static let firedKeys = "alertFiredKeys"   // newline-joined fired keys
    }

    /// Register first-launch defaults: alerts on, tiers {80, 95}, both scopes on.
    static func registerDefaults(_ d: UserDefaults = .standard) {
        d.register(defaults: [
            Key.enabled: true,
            Key.tiersCSV: "80,95",
            Key.session: true,
            Key.weekly: true,
        ])
    }

    static func enabled(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: Key.enabled) }
    static func session(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: Key.session) }
    static func weekly(_ d: UserDefaults = .standard) -> Bool { d.bool(forKey: Key.weekly) }

    static func tiers(_ d: UserDefaults = .standard) -> [Int] {
        parseTiers(d.string(forKey: Key.tiersCSV) ?? "")
    }

    static func parseTiers(_ csv: String) -> [Int] {
        Set(csv.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) })
            .sorted()
    }

    static func csv(from tiers: Set<Int>) -> String {
        tiers.sorted().map(String.init).joined(separator: ",")
    }

    static func firedKeys(_ d: UserDefaults = .standard) -> Set<String> {
        Set((d.string(forKey: Key.firedKeys) ?? "")
            .split(separator: "\n").map(String.init))
    }

    static func setFiredKeys(_ keys: Set<String>, _ d: UserDefaults = .standard) {
        d.set(keys.sorted().joined(separator: "\n"), forKey: Key.firedKeys)
    }
}
