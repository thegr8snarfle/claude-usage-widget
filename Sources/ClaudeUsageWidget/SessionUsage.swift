import Foundation

/// How close a usage window is to its limit. Mirrors the `severity` string in
/// the cache, falling back to thresholds when it's absent.
enum UsageSeverity: String, Sendable {
    case normal
    case warning
    case critical

    static func resolve(percent: Double, raw: String?) -> UsageSeverity {
        if let raw, let s = UsageSeverity(rawValue: raw.lowercased()) { return s }
        switch percent {
        case 90...: return .critical
        case 70..<90: return .warning
        default: return .normal
        }
    }
}

/// One rate-limit window as shown by `/usage` — the 5-hour session, or a weekly
/// bucket. Percent is 0...100. Dollar fields are populated only on plans whose
/// limits are expressed in dollars (null → the cap is the 100% mark).
struct UsageWindow: Identifiable, Sendable {
    let kind: String                 // "five_hour", "seven_day", "seven_day_opus", …
    let label: String                // display label
    let percent: Double              // 0...100
    let severity: UsageSeverity
    let resetsAt: Date?
    let limitDollars: Double?
    let usedDollars: Double?
    let remainingDollars: Double?
    let isPrimary: Bool              // the session window — the hero of the UI

    var id: String { kind }
    var fraction: Double { min(1, max(0, percent / 100)) }

    /// "cap" phrasing: a dollar amount when the plan uses one, else the 100% mark.
    var capDescription: String {
        if let limit = limitDollars {
            let used = usedDollars ?? (limit * fraction)
            return "\(Fmt.usd(used)) / \(Fmt.usd(limit))"
        }
        return "\(Int(percent.rounded()))% of limit"
    }
}

/// A parsed snapshot of Claude Code's cached `/usage` utilization.
struct SessionUsageSnapshot: Sendable {
    let windows: [UsageWindow]
    let fetchedAt: Date?

    /// Whether this account reports a rolling session window at all.
    ///
    /// Set by the reader from the source data (`five_hour` present, or an active
    /// `session` entry in `limits[]`) rather than derived from `windows` — the
    /// windows array is exactly what callers gate on, so deriving it from there
    /// would be circular. Accounts without one (API/console billing) must not be
    /// shown a session gauge.
    var supportsSessionWindow: Bool = true

    /// Pay-as-you-go usage beyond the plan, when the account reports any.
    var overage: OverageInfo?

    static let empty = SessionUsageSnapshot(windows: [], fetchedAt: nil)

    /// Projected outcome of the current session window, when one can be made.
    func forecast(now: Date = Date()) -> OverageForecast.Forecast? {
        guard let s = session, let reset = s.resetsAt else { return nil }
        return OverageForecast.project(percent: s.percent, resetsAt: reset, now: now)
    }

    /// The 5-hour session window — what the user most wants to watch.
    var session: UsageWindow? {
        windows.first { $0.isPrimary } ?? windows.first { $0.kind == "five_hour" }
    }

    /// Any weekly windows that are present (usually none on lighter plans).
    var weekly: [UsageWindow] {
        windows.filter { $0.kind.hasPrefix("seven_day") }
    }

    var isConnected: Bool { !windows.isEmpty }

    /// True when the cache is old enough that the percentages may be stale.
    /// (The reset countdown stays accurate regardless — `resetsAt` is absolute.)
    func isStale(now: Date = Date(), threshold: TimeInterval = 15 * 60) -> Bool {
        guard let fetchedAt else { return false }
        return now.timeIntervalSince(fetchedAt) > threshold
    }
}
