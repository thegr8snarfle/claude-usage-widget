import Foundation

/// The window of local log activity the secondary stats/chart report over.
///
/// This governs only the log-derived "Claude Code on this Mac" section — the plan's own
/// session/weekly gauges always reflect Anthropic's windows, not this choice.
enum UsagePeriod: String, CaseIterable, Sendable {
    case session
    case day
    case week
    case month

    var displayName: String {
        switch self {
        case .session: return "Session"
        case .day:     return "Today"
        case .week:    return "7 days"
        case .month:   return "30 days"
        }
    }

    /// Label for the leading stat tile.
    var tileTitle: String { displayName }

    /// Chart bucket size. Sub-day periods are bucketed hourly; longer ones daily,
    /// so the bar chart stays readable at both ends.
    var bucket: Calendar.Component { self == .month || self == .week ? .day : .hour }

    /// How many buckets between x-axis labels, so ticks stay legible.
    var axisStride: Int {
        switch self {
        case .session: return 1
        case .day:     return 4
        case .week:    return 1
        case .month:   return 5
        }
    }

    /// Number of buckets to zero-fill, so an idle stretch still draws a
    /// continuous axis.
    var bucketCount: Int {
        switch self {
        case .session: return 5      // the 5-hour window, hourly
        case .day:     return 24
        case .week:    return 7
        case .month:   return 30
        }
    }

    /// Start of the reporting window.
    ///
    /// `.session` prefers the *true* window start derived from the plan's own
    /// `resetsAt` (reset minus five hours) so it lines up exactly with the hero
    /// gauge; it falls back to a trailing five hours when no reset is known.
    /// `.day` is the calendar day; the rest are trailing windows.
    func start(now: Date = Date(),
               sessionResetsAt: Date? = nil,
               calendar: Calendar = .current) -> Date {
        switch self {
        case .session:
            if let reset = sessionResetsAt {
                let start = reset.addingTimeInterval(-5 * 3600)
                // Guard against a stale reset time that would select a window
                // in the past (or the future) rather than the one in progress.
                if start <= now, now < reset { return start }
            }
            return now.addingTimeInterval(-5 * 3600)
        case .day:
            return calendar.startOfDay(for: now)
        case .week:
            return calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        case .month:
            return calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now))!
        }
    }
}

/// UserDefaults-backed configuration for the local-activity reporting period.
/// Mirrors `AlertSettings`: raw string keys, registered defaults, and a typed
/// accessor so non-SwiftUI code can read it without `@AppStorage`.
enum UsageSettings {
    enum Key {
        static let period = "usagePeriod"
    }

    static func registerDefaults(_ d: UserDefaults = .standard) {
        d.register(defaults: [Key.period: UsagePeriod.week.rawValue])
    }

    static func period(_ d: UserDefaults = .standard) -> UsagePeriod {
        d.string(forKey: Key.period).flatMap(UsagePeriod.init(rawValue:)) ?? .week
    }
}
