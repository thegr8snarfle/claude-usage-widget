import Foundation

/// Local, editable pricing table used to *estimate* USD cost from token counts.
///
/// Costs are an estimate only. Prices are USD per **1 million** tokens and are
/// centralized here so they are easy to keep current. Cache-creation tokens are
/// priced at a single "cache write" rate (the transcripts distinguish 5-minute
/// vs 1-hour ephemeral writes; we do not model that split here).
enum Pricing {

    struct Rate {
        let input: Double        // per 1M input tokens
        let output: Double       // per 1M output tokens
        let cacheWrite: Double   // per 1M cache-creation tokens
        let cacheRead: Double    // per 1M cache-read tokens
    }

    /// Match on substrings of the model id so version bumps keep working.
    private static let table: [(needle: String, rate: Rate)] = [
        ("opus",   Rate(input: 15.0, output: 75.0, cacheWrite: 18.75, cacheRead: 1.50)),
        ("sonnet", Rate(input:  3.0, output: 15.0, cacheWrite:  3.75, cacheRead: 0.30)),
        ("haiku",  Rate(input:  0.80, output: 4.0, cacheWrite:  1.00, cacheRead: 0.08)),
        // Fable pricing not published here; fall back to Sonnet-class rates.
        ("fable",  Rate(input:  3.0, output: 15.0, cacheWrite:  3.75, cacheRead: 0.30)),
    ]

    private static let fallback = Rate(input: 3.0, output: 15.0, cacheWrite: 3.75, cacheRead: 0.30)

    static func rate(for model: String) -> Rate {
        let m = model.lowercased()
        for entry in table where m.contains(entry.needle) {
            return entry.rate
        }
        return fallback
    }

    static func cost(model: String, input: Int, output: Int, cacheCreation: Int, cacheRead: Int) -> Double {
        let r = rate(for: model)
        let million = 1_000_000.0
        return Double(input)         / million * r.input
             + Double(output)        / million * r.output
             + Double(cacheCreation) / million * r.cacheWrite
             + Double(cacheRead)     / million * r.cacheRead
    }

    /// Turn "claude-opus-4-8" into "Opus 4.8" for display.
    static func displayName(for model: String) -> String {
        var name = model
        if name.hasPrefix("claude-") { name.removeFirst("claude-".count) }
        let families = ["opus", "sonnet", "haiku", "fable"]
        for fam in families where name.hasPrefix(fam) {
            let rest = name.dropFirst(fam.count)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                .replacingOccurrences(of: "-", with: ".")
            let version = rest.split(separator: ".").prefix(2).joined(separator: ".")
            return version.isEmpty ? fam.capitalized : "\(fam.capitalized) \(version)"
        }
        return model
    }
}
