import Foundation

enum Fmt {
    /// Compact token count: 12_345 -> "12.3K", 2_400_000 -> "2.4M".
    static func tokens(_ n: Int) -> String {
        let value = Double(n)
        switch value {
        case 1_000_000...:
            return trim(value / 1_000_000) + "M"
        case 1_000...:
            return trim(value / 1_000) + "K"
        default:
            return "\(n)"
        }
    }

    static func usd(_ v: Double) -> String {
        if v >= 100 { return String(format: "$%.0f", v) }
        return String(format: "$%.2f", v)
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// Time remaining until `date`, e.g. "2h 14m", "14m 05s", "45s".
    /// Recomputed each call so a `TimelineView` can tick it live.
    static func countdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let secs = Int(date.timeIntervalSince(now).rounded(.down))
        if secs <= 0 { return "resetting…" }
        let h = secs / 3600, m = (secs % 3600) / 60, s = secs % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return String(format: "%dm %02ds", m, s) }
        return "\(s)s"
    }

    /// Coarser countdown for the menu bar, e.g. "2h", "45m", "<1m".
    static func countdownShort(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let secs = Int(date.timeIntervalSince(now).rounded(.down))
        if secs <= 0 { return "reset" }
        let h = secs / 3600, m = (secs % 3600) / 60
        if h > 0 { return "\(h)h" }
        if m > 0 { return "\(m)m" }
        return "<1m"
    }

    /// Wall-clock time, adding the weekday when it isn't today, or the date once a
    /// weekday alone would be ambiguous (a week or so away in either direction).
    static func clockTime(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        if Calendar.current.isDate(date, inSameDayAs: now) {
            f.dateFormat = "h:mm a"
        } else if abs(date.timeIntervalSince(now)) > 6 * 24 * 3600 {
            f.dateFormat = "MMM d, h:mm a"
        } else {
            f.dateFormat = "EEE h:mm a"
        }
        return f.string(from: date)
    }

    private static func trim(_ v: Double) -> String {
        v >= 10 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }
}
