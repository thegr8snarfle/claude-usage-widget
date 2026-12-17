import Foundation

/// Headless summary printed by `--dump`: the live session limits first (what the
/// user most wants), then the local token/cost rollup. Handy for verifying the
/// parsers without launching the menu-bar UI.
enum DumpMode {
    static func run() {
        printSessionUsage()
        print()
        LogParser().dumpSummary()
    }

    private static func printSessionUsage() {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude.json")

        print("Session / plan limits (from ~/.claude.json — same data as /usage)")
        print(String(repeating: "-", count: 56))

        if let account = AccountReader.read(url) {
            var line = "  Account: \(account.summary)"
            if let who = account.displayName { line += " · \(who)" }
            if let id = account.planID { line += " · \(id)" }
            print(line)
            if account.hasExtraUsageEnabled { print("  Extra usage: enabled") }
        }

        guard let snap = SessionUsageReader.read(url) else {
            print("  Could not read ~/.claude.json")
            return
        }
        if !snap.isConnected {
            print("  No cached usage yet — run /usage in Claude Code once.")
            return
        }
        for w in snap.windows {
            let reset = w.resetsAt.map { "resets in \(Fmt.countdown(to: $0)) (\(Fmt.clockTime($0)))" } ?? "no reset"
            print("  \(w.label)")
            print("    \(Int(w.percent.rounded()))% · \(w.severity.rawValue) · \(w.capDescription) · \(reset)")
            if w.kind == "seven_day", let b = snap.breakdown, b.isCurrent(), !b.visibleRows.isEmpty {
                let split = b.visibleRows.map { "\($0.name) \(Int($0.share.rounded()))%" }
                print("    by product: \(split.joined(separator: ", "))")
            }
        }
        if let f = snap.forecast() {
            if let out = f.exhaustedAt {
                print("  Forecast: 100% by \(Fmt.clockTime(out)) at the current rate (estimate)")
            } else {
                print("  Forecast: ~\(Int(f.projectedPercent.rounded()))% by reset at the current rate (estimate)")
            }
        }
        if let o = snap.overage, o.isRelevant {
            var line = "  Extra usage: \(o.isEnabled ? "enabled" : "disabled")"
            if let s = o.summary { line += " · \(s)" }
            if o.spendLimitReached { line += " · LIMIT REACHED" }
            if let r = o.disabledReason { line += " · \(r)" }
            print(line)
        }
        if let fetched = snap.fetchedAt {
            print("  cache fetched \(Fmt.relative(fetched))\(snap.isStale() ? " (stale)" : "")")
        }
    }
}
