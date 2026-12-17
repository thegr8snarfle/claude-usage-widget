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

/// One Anthropic product's part of the week's usage (Claude Code, Chats, …).
struct ProductUsage: Identifiable, Sendable, Equatable {
    let key: String                  // "claude_code", "chat", "cowork", "other", …
    let name: String                 // Anthropic's own display name
    let share: Double                // 0...100, percent of this week's usage
    let shareOfLimit: Double?        // 0...100, percent of the weekly limit

    var id: String { key }
}

/// Anthropic's split of the weekly (all models) window by product. It covers the
/// whole plan, so it must never be combined with the estimates from local logs.
struct WeeklyBreakdown: Sendable, Equatable {
    let asOf: Date?
    let windowStartedAt: Date?
    let rows: [ProductUsage]         // in the order Anthropic sends them

    /// Products that were actually used.
    var visibleRows: [ProductUsage] { rows.filter { $0.share > 0 } }

    /// False once the week it describes has ended, so an old split never sits under
    /// a bar that has since reset. Without any date we can't vouch for it either.
    func isCurrent(now: Date = Date()) -> Bool {
        guard let start = windowStartedAt ?? asOf else { return false }
        return now.timeIntervalSince(start) < 7 * 24 * 3600
    }

    /// When the split is noticeably older than the reading shown beside it, its time.
    func lagTime(behind reading: Date?, threshold: TimeInterval = 10 * 60) -> Date? {
        guard let asOf, let reading, reading.timeIntervalSince(asOf) > threshold else { return nil }
        return asOf
    }

    /// Widths that fill `total` in proportion to `shares`, with `gap` between
    /// neighbors. Slivers are raised to `minimum`; the others give up the space.
    static func segmentWidths(shares: [Double], total: Double,
                              gap: Double, minimum: Double) -> [Double] {
        let sum = shares.reduce(0, +)
        let available = total - gap * Double(max(0, shares.count - 1))
        guard sum > 0, available > minimum * Double(shares.count) else { return shares.map { _ in 0 } }
        let raw = shares.map { $0 / sum * available }
        let spare = raw.reduce(0) { $0 + max(0, $1 - minimum) }
        let needed = raw.reduce(0) { $0 + max(0, minimum - $1) }
        return raw.map { $0 <= minimum ? minimum : $0 - needed * ($0 - minimum) / spare }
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

    /// Which products the weekly window went to, when the account reports it.
    var breakdown: WeeklyBreakdown?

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
