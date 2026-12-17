import Foundation

/// Reads Claude Code's own cache of the `/usage` data from `~/.claude.json`
/// (`cachedUsageUtilization.utilization`) and maps it to `UsageWindow`s.
///
/// This is the same data `/usage` displays: the 5-hour session window's percent,
/// its reset time, per-window severity, and (on dollar-metered plans) the dollar
/// cap. No network call or auth is involved — we just read the local cache that
/// Claude Code refreshes as you use it.
enum SessionUsageReader {

    // Only the fields we need; everything else in the huge config is ignored.
    private struct RawFile: Decodable {
        let cachedUsageUtilization: Cache?
    }
    private struct Cache: Decodable {
        let fetchedAtMs: Double?
        let utilization: Utilization?
    }
    private struct Utilization: Decodable {
        let five_hour: Window?
        let seven_day: Window?
        let seven_day_opus: Window?
        let seven_day_sonnet: Window?
        let limits: [LimitEntry]?
        let extra_usage: ExtraUsage?
        let spend: Spend?
        let seven_day_breakdown: Lenient<Breakdown>?
    }
    /// Swallows a decoding failure. One mistyped field would otherwise fail the whole
    /// file and blank the gauges; this one is undocumented and purely additive.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct Breakdown: Decodable {
        let as_of: String?
        let window_started_at: String?
        let rows: [Lenient<BreakdownRow>]
    }
    private struct BreakdownRow: Decodable {
        let key: String
        let display_name: String?
        let percent: Double
        let percent_of_limit: Double?
    }
    /// Pay-as-you-go usage past the plan's limits.
    private struct ExtraUsage: Decodable {
        let is_enabled: Bool?
        let monthly_limit: Double?
        let used_credits: Double?
        let utilization: Double?
        let currency: String?
        let disabled_reason: String?
        let spend_limit_reached: Bool?
        let credits_ever_enabled: Bool?
    }
    /// Authoritative spend, reported in *minor* units (cents) with an exponent.
    private struct Spend: Decodable {
        let used: Money?
        let limit: Money?
        let percent: Double?
        let severity: String?
        let enabled: Bool?
        let disabled_reason: String?
    }
    private struct Money: Decodable {
        let amount_minor: Double?
        let currency: String?
        let exponent: Int?

        /// Convert to major units — never assume cents; honor the exponent.
        var major: Double? {
            guard let amount_minor else { return nil }
            return amount_minor / pow(10, Double(exponent ?? 2))
        }
    }
    private struct Window: Decodable {
        let utilization: Double?
        let resets_at: String?
        let limit_dollars: Double?
        let used_dollars: Double?
        let remaining_dollars: Double?
    }
    private struct LimitEntry: Decodable {
        let kind: String?
        let group: String?
        let percent: Double?
        let severity: String?
        let resets_at: String?
        let is_active: Bool?
    }

    /// Read + decode. Returns `nil` only when the file can't be read/decoded;
    /// a readable file with no usage cache yields a connected-but-empty snapshot.
    static func read(_ url: URL) -> SessionUsageSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let raw = try? JSONDecoder().decode(RawFile.self, from: data) else { return nil }

        let fetchedAt = raw.cachedUsageUtilization?.fetchedAtMs
            .map { Date(timeIntervalSince1970: $0 / 1000) }

        guard let u = raw.cachedUsageUtilization?.utilization else {
            // No utilization block at all: we can't tell whether this account has a
            // session window, so don't claim it doesn't.
            return SessionUsageSnapshot(windows: [], fetchedAt: fetchedAt)
        }

        // Does this account have a rolling session window at all? Decided from the
        // source data, before any window is built, so the UI can hide the gauge for
        // accounts that simply don't have one (rather than showing an empty gauge).
        let activeSessionLimit = u.limits?.contains {
            ($0.kind == "session" || $0.group == "session") && ($0.is_active ?? true)
        } ?? false
        let supportsSession = (u.five_hour?.utilization != nil) || activeSessionLimit

        /// The window fields use raw bucket names (`five_hour`) but `limits[]`
        /// entries use normalized ones (`session`, `weekly_all`). Without this
        /// mapping the lookup below never matches, and the server's own severity is
        /// silently discarded in favor of the percent heuristic.
        func limitsAlias(for kind: String) -> String {
            switch kind {
            case "five_hour": return "session"
            case "seven_day": return "weekly_all"
            default: return kind
            }
        }

        func severity(kind: String, percent: Double) -> UsageSeverity {
            let alias = limitsAlias(for: kind)
            let raw = u.limits?.first {
                $0.kind == kind || $0.group == kind || $0.kind == alias || $0.group == alias
            }?.severity
            return UsageSeverity.resolve(percent: percent, raw: raw)
        }

        var windows: [UsageWindow] = []
        func add(_ w: Window?, kind: String, label: String, primary: Bool) {
            guard let w, let pct = w.utilization else { return }
            windows.append(UsageWindow(
                kind: kind,
                label: label,
                percent: pct,
                severity: severity(kind: kind, percent: pct),
                resetsAt: DateUtil.parseISO(w.resets_at),
                limitDollars: w.limit_dollars,
                usedDollars: w.used_dollars,
                remainingDollars: w.remaining_dollars,
                isPrimary: primary
            ))
        }

        add(u.five_hour, kind: "five_hour", label: "Session · 5-hour window", primary: true)
        add(u.seven_day, kind: "seven_day", label: "Weekly · all models", primary: false)
        add(u.seven_day_opus, kind: "seven_day_opus", label: "Weekly · Opus", primary: false)
        add(u.seven_day_sonnet, kind: "seven_day_sonnet", label: "Weekly · Sonnet", primary: false)

        // Fallback: if the session window wasn't in `five_hour`, synthesize it
        // from the normalized `limits[]` (an active session entry).
        if !windows.contains(where: { $0.isPrimary }),
           let s = u.limits?.first(where: { ($0.kind == "session" || $0.group == "session") && ($0.is_active ?? true) }),
           let pct = s.percent {
            windows.insert(UsageWindow(
                kind: "five_hour",
                label: "Session · 5-hour window",
                percent: pct,
                severity: UsageSeverity.resolve(percent: pct, raw: s.severity),
                resetsAt: DateUtil.parseISO(s.resets_at),
                limitDollars: nil, usedDollars: nil, remainingDollars: nil,
                isPrimary: true
            ), at: 0)
        }

        return SessionUsageSnapshot(windows: windows, fetchedAt: fetchedAt,
                                    supportsSessionWindow: supportsSession,
                                    overage: overage(u),
                                    breakdown: breakdown(u))
    }

    private static func breakdown(_ u: Utilization) -> WeeklyBreakdown? {
        guard let b = u.seven_day_breakdown?.value else { return nil }
        let rows = b.rows.compactMap(\.value).map {
            ProductUsage(key: $0.key, name: $0.display_name ?? $0.key,
                         share: $0.percent, shareOfLimit: $0.percent_of_limit)
        }
        guard !rows.isEmpty else { return nil }
        return WeeklyBreakdown(asOf: DateUtil.parseISO(b.as_of),
                               windowStartedAt: DateUtil.parseISO(b.window_started_at),
                               rows: rows)
    }

    /// Merge the two overage-related blocks into one model. `extra_usage` carries
    /// the on/off state and credit counts; `spend` carries the authoritative money.
    private static func overage(_ u: Utilization) -> OverageInfo? {
        // Neither block present ⇒ this account has no overage concept at all.
        guard u.extra_usage != nil || u.spend != nil else { return nil }
        let x = u.extra_usage
        let s = u.spend

        // Prefer `spend` for money (authoritative, minor units) and fall back to
        // the credit counts in `extra_usage`.
        let used = s?.used?.major ?? x?.used_credits
        let limit = s?.limit?.major ?? x?.monthly_limit
        let percent = s?.percent ?? x?.utilization

        return OverageInfo(
            isEnabled: x?.is_enabled ?? s?.enabled ?? false,
            everEnabled: x?.credits_ever_enabled ?? false,
            spendLimitReached: x?.spend_limit_reached ?? false,
            disabledReason: x?.disabled_reason ?? s?.disabled_reason,
            usedDollars: used,
            limitDollars: limit,
            percent: percent,
            severity: percent.map { UsageSeverity.resolve(percent: $0, raw: s?.severity) },
            currency: x?.currency ?? s?.used?.currency
        )
    }
}
