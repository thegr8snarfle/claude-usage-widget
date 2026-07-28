import Foundation

/// A single billable model response, parsed from a Claude Code transcript line.
struct UsageEvent: Identifiable {
    let id: String          // dedup key: "<messageId>:<requestId>"
    let timestamp: Date
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let cacheCreationTokens: Int
    let cacheReadTokens: Int
    let project: String      // derived from the transcript directory name

    /// Total tokens moved (all four buckets).
    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }

    /// Estimated USD cost for this event, using the local pricing table.
    var costUSD: Double {
        Pricing.cost(
            model: model,
            input: inputTokens,
            output: outputTokens,
            cacheCreation: cacheCreationTokens,
            cacheRead: cacheReadTokens
        )
    }
}

/// Usage rolled up for a single calendar day (local time).
struct DailyUsage: Identifiable {
    let date: Date           // start of day, local
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    var costUSD: Double = 0
    var eventCount: Int = 0

    var id: Date { date }

    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }
}

/// Aggregate totals across the whole visible window.
struct UsageTotals {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    var costUSD: Double = 0
    var eventCount: Int = 0

    var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }
}

/// Usage attributed to one model, for the breakdown view.
struct ModelUsage: Identifiable {
    let model: String
    var totalTokens: Int = 0
    var costUSD: Double = 0
    var id: String { model }

    /// Short, friendly label (e.g. "Opus 4.8" from "claude-opus-4-8").
    var displayName: String { Pricing.displayName(for: model) }
}
