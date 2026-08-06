import Foundation

/// Reads Claude Code transcript files (`~/.claude/projects/**/*.jsonl`) and turns
/// them into `UsageEvent`s, then aggregates by day and by model.
///
/// All work here is pure / off the main actor so it can run on a background task.
struct LogParser: Sendable {

    let projectsRoot: URL

    init(projectsRoot: URL? = nil) {
        if let projectsRoot {
            self.projectsRoot = projectsRoot
        } else {
            self.projectsRoot = FileManager.default
                .homeDirectoryForCurrentUser
                .appendingPathComponent(".claude/projects", isDirectory: true)
        }
    }

    // MARK: JSON shape (only the fields we need)

    private struct Line: Decodable {
        let type: String?
        let timestamp: String?
        let requestId: String?
        let uuid: String?
        let message: Message?

        struct Message: Decodable {
            let id: String?
            let model: String?
            let usage: Usage?
        }
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
        }
    }

    /// Build fresh ISO-8601 parsers (formatters aren't `Sendable`, so we make
    /// them per parse run rather than sharing global state).
    private static func makeDateParser() -> (String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return { s in withFrac.date(from: s) ?? plain.date(from: s) }
    }

    // MARK: Reading

    /// Parse every transcript into a de-duplicated list of usage events.
    func loadEvents() -> [UsageEvent] {
        let parseDate = Self.makeDateParser()
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: projectsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let decoder = JSONDecoder()
        var seen = Set<String>()
        var events: [UsageEvent] = []

        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let project = url.deletingLastPathComponent().lastPathComponent
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }

            content.enumerateLines { rawLine, _ in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
                guard let line = try? decoder.decode(Line.self, from: data) else { return }
                guard line.type == "assistant",
                      let usage = line.message?.usage,
                      let tsString = line.timestamp,
                      let ts = parseDate(tsString) else { return }

                let input = usage.input_tokens ?? 0
                let output = usage.output_tokens ?? 0
                let cacheCreate = usage.cache_creation_input_tokens ?? 0
                let cacheRead = usage.cache_read_input_tokens ?? 0
                if input == 0 && output == 0 && cacheCreate == 0 && cacheRead == 0 { return }

                // De-dup: the same assistant message can appear across resumed
                // session files. Key on message id + request id.
                let key = "\(line.message?.id ?? line.uuid ?? UUID().uuidString):\(line.requestId ?? "")"
                if seen.contains(key) { return }
                seen.insert(key)

                events.append(UsageEvent(
                    id: key,
                    timestamp: ts,
                    model: line.message?.model ?? "unknown",
                    inputTokens: input,
                    outputTokens: output,
                    cacheCreationTokens: cacheCreate,
                    cacheReadTokens: cacheRead,
                    project: project
                ))
            }
        }
        return events
    }

    // MARK: Aggregation (pure functions — unit-test friendly)

    static func dailyUsage(from events: [UsageEvent], calendar: Calendar = .current) -> [DailyUsage] {
        bucketed(events, by: .day, calendar: calendar)
    }

    /// Roll events up into buckets of an arbitrary calendar unit (`.day` for the
    /// multi-day charts, `.hour` for the session/today views). `DailyUsage` is
    /// reused as the bucket type — `date` is the start of the bucket, whatever
    /// its size.
    static func bucketed(_ events: [UsageEvent],
                         by unit: Calendar.Component,
                         calendar: Calendar = .current) -> [DailyUsage] {
        var buckets: [Date: DailyUsage] = [:]
        for e in events {
            let day = Self.floor(e.timestamp, to: unit, calendar: calendar)
            var bucket = buckets[day] ?? DailyUsage(date: day)
            bucket.inputTokens += e.inputTokens
            bucket.outputTokens += e.outputTokens
            bucket.cacheCreationTokens += e.cacheCreationTokens
            bucket.cacheReadTokens += e.cacheReadTokens
            bucket.costUSD += e.costUSD
            bucket.eventCount += 1
            buckets[day] = bucket
        }
        return buckets.values.sorted { $0.date < $1.date }
    }

    /// Truncate a date to the start of its bucket.
    static func floor(_ date: Date, to unit: Calendar.Component,
                      calendar: Calendar = .current) -> Date {
        if unit == .day { return calendar.startOfDay(for: date) }
        return calendar.dateInterval(of: unit, for: date)?.start
            ?? calendar.startOfDay(for: date)
    }

    static func totals(from events: [UsageEvent]) -> UsageTotals {
        var t = UsageTotals()
        for e in events {
            t.inputTokens += e.inputTokens
            t.outputTokens += e.outputTokens
            t.cacheCreationTokens += e.cacheCreationTokens
            t.cacheReadTokens += e.cacheReadTokens
            t.costUSD += e.costUSD
            t.eventCount += 1
        }
        return t
    }

    // MARK: Headless summary (used by the `--dump` CLI mode)

    /// Parse all logs and print a plain-text summary to stdout. Useful for
    /// sanity-checking the parser without launching the menu-bar UI.
    func dumpSummary() {
        let events = loadEvents()
        let totals = Self.totals(from: events)
        let models = Self.modelBreakdown(from: events)
        let days = Self.dailyUsage(from: events)

        print("Claude Usage — parsed \(events.count) billable events from \(projectsRoot.path)")
        print(String(repeating: "-", count: 56))
        print("Totals: \(Fmt.tokens(totals.totalTokens)) tokens · \(Fmt.usd(totals.costUSD)) (est.)")
        print("  input=\(totals.inputTokens) output=\(totals.outputTokens) cacheWrite=\(totals.cacheCreationTokens) cacheRead=\(totals.cacheReadTokens)")
        print("\nBy model:")
        for m in models {
            print("  \(m.displayName.padding(toLength: 14, withPad: " ", startingAt: 0)) \(Fmt.tokens(m.totalTokens)) tok · \(Fmt.usd(m.costUSD))")
        }
        print("\nRecent days:")
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        for d in days.suffix(10) {
            print("  \(df.string(from: d.date))  \(Fmt.usd(d.costUSD).padding(toLength: 8, withPad: " ", startingAt: 0)) \(Fmt.tokens(d.totalTokens)) tok  (\(d.eventCount) req)")
        }
    }

    static func modelBreakdown(from events: [UsageEvent]) -> [ModelUsage] {
        var buckets: [String: ModelUsage] = [:]
        for e in events {
            var m = buckets[e.model] ?? ModelUsage(model: e.model)
            m.totalTokens += e.totalTokens
            m.costUSD += e.costUSD
            buckets[e.model] = m
        }
        return buckets.values.sorted { $0.costUSD > $1.costUSD }
    }
}
