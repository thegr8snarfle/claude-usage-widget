import Foundation

/// A toast to show because a window crossed a tier.
struct PendingAlert: Sendable {
    let windowKind: String
    let windowLabel: String
    let tier: Int
    let capDescription: String
    let resetsAt: Date?

    var title: String { "\(windowLabel) at \(tier)%" }
    var body: String {
        var parts = [capDescription]
        if resetsAt != nil { parts.append("resets in \(Fmt.countdown(to: resetsAt))") }
        return parts.joined(separator: " · ")
    }
    /// Stable per window+tier; the notifier appends a timestamp so repeats don't coalesce.
    var identifier: String { "\(windowKind)-\(tier)" }
}

/// Which windows/tiers are armed (decoupled from UserDefaults so the logic is pure).
struct AlertConfig: Sendable {
    let tiers: [Int]
    let session: Bool
    let weekly: Bool
}

enum AlertEvaluator {
    /// Rising-edge detection across windows and tiers. Returns the toasts to show
    /// now and the updated fired-key set.
    ///
    /// A fired key is `"kind|tier|resetTag"` where `resetTag` identifies the current
    /// reset period — so a key re-arms automatically when the window rolls over, and
    /// never re-fires within the same window (the set is persisted across launches).
    /// When several tiers cross in one update, only the highest emits a toast, but all
    /// crossed tiers are marked fired so lower ones don't fire later.
    static func evaluate(
        windows: [UsageWindow],
        config: AlertConfig,
        alreadyFired: Set<String>
    ) -> (alerts: [PendingAlert], firedKeys: Set<String>) {
        var fired = prune(alreadyFired, windows: windows)
        guard !config.tiers.isEmpty else { return ([], fired) }

        var alerts: [PendingAlert] = []
        for window in windows where inScope(window, config) {
            let tag = resetTag(window.resetsAt)
            var highest: Int?
            for tier in config.tiers where window.percent >= Double(tier) {
                let key = "\(window.kind)|\(tier)|\(tag)"
                if fired.insert(key).inserted {
                    highest = max(highest ?? tier, tier)
                }
            }
            if let tier = highest {
                alerts.append(PendingAlert(
                    windowKind: window.kind,
                    windowLabel: window.label,
                    tier: tier,
                    capDescription: window.capDescription,
                    resetsAt: window.resetsAt
                ))
            }
        }
        return (alerts, fired)
    }

    private static func inScope(_ w: UsageWindow, _ c: AlertConfig) -> Bool {
        w.kind.hasPrefix("seven_day") ? c.weekly : c.session
    }

    /// Reset period identity, formatter-free (Sendable-safe): whole-second epoch, or
    /// "none" when a window has no reset time.
    private static func resetTag(_ date: Date?) -> String {
        guard let date else { return "none" }
        return String(Int(date.timeIntervalSince1970))
    }

    /// Drop fired keys whose reset tag no longer matches any current window so the
    /// persisted set can't grow without bound.
    private static func prune(_ fired: Set<String>, windows: [UsageWindow]) -> Set<String> {
        let live = Set(windows.map { resetTag($0.resetsAt) })
        return fired.filter { key in
            guard let tag = key.split(separator: "|").last.map(String.init) else { return false }
            return live.contains(tag)
        }
    }
}
