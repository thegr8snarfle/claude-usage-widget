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

    /// Rates by family, newest version first. An unlisted version takes the family's
    /// first entry, so a new release is priced like its closest known relative.
    /// `cacheWrite` is the 5-minute rate.
    private static let table: [String: [(version: String, rate: Rate)]] = [
        "opus": [
            ("5.5", Rate(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.20)),
            ("5",   opus5), ("4.8", opus5), ("4.7", opus5), ("4.6", opus5), ("4.5", opus5),
            ("4.1", legacyOpus), ("4", legacyOpus), ("3", legacyOpus),
        ],
        "sonnet": [
            ("5.5", Rate(input: 2, output: 10, cacheWrite: 2.50, cacheRead: 0.10)),
            ("5",   Rate(input: 2, output: 10, cacheWrite: 2.50, cacheRead: 0.20)),
            ("4.6", sonnet4), ("4.5", sonnet4), ("4", sonnet4), ("3.7", sonnet4), ("3.5", sonnet4),
        ],
        "haiku": [
            // Prompts over 100K tokens cost 5x this; not modeled here.
            ("5.5", Rate(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01)),
            ("4.5", Rate(input: 1, output: 5, cacheWrite: 1.25, cacheRead: 0.10)),
            ("3.5", Rate(input: 0.80, output: 4, cacheWrite: 1, cacheRead: 0.08)),
        ],
        "fable": [
            ("5.2", Rate(input: 8, output: 40, cacheWrite: 10, cacheRead: 0.20)),
            ("5.1", Rate(input: 10, output: 50, cacheWrite: 12.50, cacheRead: 0.25)),
            ("5",   Rate(input: 10, output: 50, cacheWrite: 12.50, cacheRead: 1.00)),
        ],
    ]

    private static let opus5 = Rate(input: 5, output: 25, cacheWrite: 6.25, cacheRead: 0.50)
    private static let legacyOpus = Rate(input: 15, output: 75, cacheWrite: 18.75, cacheRead: 1.50)
    private static let sonnet4 = Rate(input: 3, output: 15, cacheWrite: 3.75, cacheRead: 0.30)
    private static let fallback = sonnet4

    static func rate(for model: String) -> Rate {
        let parts = model.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let i = parts.firstIndex(where: { table[$0] != nil }),
              let versions = table[parts[i]] else { return fallback }

        // "claude-opus-4-8" puts the version after the family, "claude-3-5-haiku-…"
        // before it. Longer numbers are release dates, not versions.
        func isVersionPart(_ s: String) -> Bool { s.count <= 2 && Int(s) != nil }
        var version = Array(parts[(i + 1)...].prefix(while: isVersionPart))
        if version.isEmpty { version = parts[..<i].filter(isVersionPart) }
        let key = version.prefix(2).joined(separator: ".")
        return versions.first { $0.version == key }?.rate ?? versions.first?.rate ?? fallback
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
