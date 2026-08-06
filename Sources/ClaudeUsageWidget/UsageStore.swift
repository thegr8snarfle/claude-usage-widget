import Foundation
import Combine

/// Observable source of truth for the UI. Re-parses the transcripts on a timer
/// so the menu-bar view stays "running" / live.
@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var days: [DailyUsage] = []
    @Published private(set) var totals = UsageTotals()

    /// Today's usage specifically, computed independently of `period` — the
    /// menu-bar label falls back to it, and that readout must not change meaning
    /// when someone picks a different reporting period.
    @Published private(set) var today = UsageTotals()
    @Published private(set) var models: [ModelUsage] = []
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var isLoading = false

    /// The reporting window for everything in this store. Persisted in
    /// `UserDefaults`; setting it re-parses immediately so the UI updates on
    /// selection rather than waiting for the next tick.
    @Published var period: UsagePeriod = UsageSettings.period() {
        didSet {
            guard period != oldValue else { return }
            UserDefaults.standard.set(period.rawValue, forKey: UsageSettings.Key.period)
            Task { await refresh() }
        }
    }

    /// Start of the current session window, when known — lets `.session` line up
    /// exactly with the hero gauge instead of approximating a trailing 5 hours.
    var sessionResetsAt: Date?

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
        let period = self.period
        let cutoff = period.start(now: Date(), sessionResetsAt: sessionResetsAt)

        // Parse + aggregate off the main actor.
        let result = await Task.detached(priority: .utility) { () -> ([DailyUsage], UsageTotals, [ModelUsage], UsageTotals) in
            let events = parser.loadEvents()
            let recent = events.filter { $0.timestamp >= cutoff }

            // `totals` and `modelBreakdown` are period-agnostic — filtering the
            // event array is all a new period needs.
            let days = LogParser.bucketed(recent, by: period.bucket)
            let totals = LogParser.totals(from: recent)
            let models = LogParser.modelBreakdown(from: recent)

            // Computed from the full event array, not `recent`: a short period
            // (e.g. session) must not shrink today's figure.
            let dayStart = Calendar.current.startOfDay(for: Date())
            let today = LogParser.totals(from: events.filter { $0.timestamp >= dayStart })
            return (days, totals, models, today)
        }.value

        self.days = Self.fillGaps(result.0, period: period, from: cutoff)
        self.totals = result.1
        self.models = result.2
        self.today = result.3
        self.lastRefresh = Date()
    }


    /// Ensure every bucket in the window is present (zero-filled) so the bar chart
    /// shows a continuous axis even across idle stretches. Walks forward from the
    /// window start so it works for hourly buckets as well as daily.
    private static func fillGaps(_ days: [DailyUsage],
                                 period: UsagePeriod,
                                 from cutoff: Date) -> [DailyUsage] {
        let cal = Calendar.current
        let unit = period.bucket
        let byBucket = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        let start = LogParser.floor(cutoff, to: unit, calendar: cal)
        var out: [DailyUsage] = []
        for offset in 0..<period.bucketCount {
            guard let bucket = cal.date(byAdding: unit, value: offset, to: start) else { break }
            out.append(byBucket[bucket] ?? DailyUsage(date: bucket))
        }
        return out
    }
}
