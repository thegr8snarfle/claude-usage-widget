import Foundation

/// Pay-as-you-go usage beyond the plan's included limits ("extra usage" /
/// credits), as reported by Claude Code's own cache.
///
/// Distinct from everything else in this app: these are **authoritative** dollar
/// figures from Anthropic, not the local log-derived estimates in `Pricing.swift`.
/// Never blend the two in one number.
struct OverageInfo: Sendable {
    /// Whether extra usage is currently switched on for this account.
    let isEnabled: Bool
    /// True if extra usage was ever active — lets the UI stay silent for accounts
    /// that have never used it, instead of advertising a feature they don't have.
    let everEnabled: Bool
    /// Hard stop reached: further usage is blocked until the limit is raised.
    let spendLimitReached: Bool
    /// Why it's off, when the server says (e.g. "org_level_disabled").
    let disabledReason: String?

    /// Spend so far in the current billing period, in major units (dollars).
    let usedDollars: Double?
    /// Ceiling for that spend, when one is set.
    let limitDollars: Double?
    /// Percent of the spend limit consumed, when the server computes it.
    let percent: Double?
    let severity: UsageSeverity?
    let currency: String?

    /// Whether there's anything worth showing the user.
    var isRelevant: Bool { isEnabled || everEnabled || spendLimitReached }

    /// e.g. "$4.20 of $50" / "$4.20" when no ceiling is set.
    var summary: String? {
        guard let used = usedDollars else { return nil }
        guard let limit = limitDollars else { return Fmt.usd(used) }
        return "\(Fmt.usd(used)) of \(Fmt.usd(limit))"
    }
}

/// Projects whether the current session window will run out before it resets.
///
/// Deliberately a pure function on the model layer, not view code, so `--dump`
/// and tests can exercise it. Uses the simple average-rate model: usage so far
/// divided by time elapsed in the window, extended to the reset.
enum OverageForecast {

    struct Forecast: Sendable {
        /// Projected percent at reset (may exceed 100).
        let projectedPercent: Double
        /// When the window is projected to hit 100%, if it does before reset.
        let exhaustedAt: Date?
        var willExhaust: Bool { exhaustedAt != nil }
    }

    /// The standard session window. Reset times are absolute, so the window start
    /// is derived rather than assumed.
    static let windowLength: TimeInterval = 5 * 3600

    /// Minimum elapsed time before a projection means anything. Early in a window
    /// a couple of requests extrapolate to absurd numbers, and a confidently wrong
    /// forecast is worse than none — so we return nil instead.
    static let minimumElapsed: TimeInterval = 15 * 60

    static func project(percent: Double,
                        resetsAt: Date,
                        windowLength: TimeInterval = OverageForecast.windowLength,
                        now: Date = Date()) -> Forecast? {
        let remaining = resetsAt.timeIntervalSince(now)
        // Already reset, or a reset time we can't make sense of.
        guard remaining > 0, remaining <= windowLength else { return nil }

        let elapsed = windowLength - remaining
        guard elapsed >= minimumElapsed, percent > 0 else { return nil }

        let ratePerSecond = percent / elapsed
        let projected = percent + ratePerSecond * remaining

        var exhaustedAt: Date?
        if projected > 100 {
            let secondsToFull = (100 - percent) / ratePerSecond
            if secondsToFull <= remaining {
                exhaustedAt = now.addingTimeInterval(secondsToFull)
            }
        }
        return Forecast(projectedPercent: projected, exhaustedAt: exhaustedAt)
    }
}
