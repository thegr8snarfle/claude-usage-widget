import Foundation
import Combine

/// Observable source of truth for the UI. Re-parses the transcripts on a timer
/// so the menu-bar view stays "running" / live.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var days: [DailyUsage] = []
    @Published private(set) var totals = UsageTotals()
    @Published private(set) var models: [ModelUsage] = []
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var isLoading = false

    /// How many trailing days to keep in the charts.
    let windowDays = 14

    /// Refresh cadence in seconds.
    let refreshInterval: TimeInterval = 15

    private let parser = LogParser()
    private var timer: Timer?
    private var started = false

    /// Idempotent: safe to call from multiple `.onAppear`s without stacking
    /// timers or duplicate parses.
    func start() {
        guard !started else { return }
        started = true
        Task { await refresh() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        started = false
    }

    func refresh() async {
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        let parser = self.parser
        let window = windowDays

        // Parse + aggregate off the main actor.
        let result = await Task.detached(priority: .utility) { () -> ([DailyUsage], UsageTotals, [ModelUsage]) in
            let events = parser.loadEvents()

            let cal = Calendar.current
            let cutoff = cal.date(byAdding: .day, value: -(window - 1), to: cal.startOfDay(for: Date()))!
            let recent = events.filter { $0.timestamp >= cutoff }

            let days = LogParser.dailyUsage(from: recent)
            let totals = LogParser.totals(from: recent)
            let models = LogParser.modelBreakdown(from: recent)
            return (days, totals, models)
        }.value

        self.days = Self.fillGaps(result.0, windowDays: window)
        self.totals = result.1
        self.models = result.2
        self.lastRefresh = Date()
    }

    /// Convenience: today's rolled-up usage (start of local day).
    var today: DailyUsage {
        let start = Calendar.current.startOfDay(for: Date())
        return days.first { Calendar.current.isDate($0.date, inSameDayAs: start) }
            ?? DailyUsage(date: start)
    }

    /// Ensure every day in the window is present (zero-filled) so the bar chart
    /// shows a continuous axis even on idle days.
    private static func fillGaps(_ days: [DailyUsage], windowDays: Int) -> [DailyUsage] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
        var out: [DailyUsage] = []
        for offset in stride(from: windowDays - 1, through: 0, by: -1) {
            let day = cal.date(byAdding: .day, value: -offset, to: today)!
            out.append(byDay[day] ?? DailyUsage(date: day))
        }
        return out
    }
}
