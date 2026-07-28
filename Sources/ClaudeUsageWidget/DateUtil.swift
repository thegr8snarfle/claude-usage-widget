import Foundation

/// Tolerant ISO-8601 parsing. Handles the two shapes we see in Claude's files:
///   - transcript timestamps:  "2026-07-25T16:58:43.826Z"        (millis, Z)
///   - usage-cache timestamps:  "2026-07-28T08:39:59.640741+00:00" (micros, offset)
///
/// `ISO8601DateFormatter` is finicky about fractional-second precision, so we
/// try it a couple of ways and finally strip fractional seconds and retry.
enum DateUtil {
    static func parseISO(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }

        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: s) { return d }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let d = plain.date(from: s) { return d }

        // Last resort: drop the fractional seconds entirely (e.g. 6-digit micros
        // that the formatter rejects) and parse the remainder.
        let stripped = s.replacingOccurrences(
            of: #"\.\d+"#, with: "", options: .regularExpression
        )
        return plain.date(from: stripped)
    }
}
