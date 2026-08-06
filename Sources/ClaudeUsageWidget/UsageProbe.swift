import Foundation

/// A fresh, authoritative reading of the session window, obtained by asking the
/// CLI directly instead of waiting for its ~hourly cache write.
struct ProbeResult: Sendable {
    let percent: Double
    let resetsAt: Date?
    let fetchedAt: Date
}

/// Actively fetches true `/usage` data by shelling out to `claude -p "/usage"`.
///
/// Why this exists: `~/.claude.json`'s `cachedUsageUtilization` only refreshes
/// roughly hourly (or when you run `/usage`), so a passive cache mirror looks
/// frozen mid-session. `claude -p "/usage"` prints the *current* session number
/// at **zero token cost** (it adds no billable model turn) — it just doesn't
/// persist that number back to the cache. So we run it ourselves and parse it.
///
/// To stay honest to "no work while the CLI is idle" (and avoid needless process
/// spawns), the caller only probes while an interactive session is active — see
/// `sessionActive()`. Each probe's throwaway transcript is corralled into one
/// dedicated project dir (via a fixed working directory) and purged, so real
/// project dirs stay clean.
enum UsageProbe {
    /// Marker substring shared by the probe's working-dir name and the transcript
    /// project dirs derived from it. **Load-bearing:** `claude` names each project
    /// dir after its cwd path (non-alphanumerics → dashes), so keeping this as the
    /// working dir's *leaf* name is what lets `purgeProbeTranscripts()` find them.
    /// Rename one without the other and transcripts silently accumulate.
    private static let probeDirName = "claude-usage-probe"

    /// Working dir for the probe. `claude` groups transcripts by cwd, so pointing
    /// every probe at this one path isolates their throwaway sessions in a single
    /// purgeable project dir instead of littering the dir you were working in.
    ///
    /// Lives in this app's own per-user cache container (Caches, not Application
    /// Support: it's disposable scratch, recreated on every `fetch()`, so an OS
    /// cache purge costs nothing). Deliberately **not** `/tmp` — that's world-
    /// writable and shared across accounts (`drwxrwxrwt`), so another local user
    /// could pre-create the path and hand us a cwd we don't control.
    private static let probeCWD: URL = {
        let base = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory  // per-user /var/folders/…/T — never /tmp
        return base.appendingPathComponent(AppInfo.bundleID)
                   .appendingPathComponent(probeDirName)
    }()

    /// The pre-Caches location, cleaned up on first probe. See `probeCWD`.
    private static let legacyProbeCWD = URL(fileURLWithPath: "/tmp/claude-usage-probe")

    // MARK: - Active-session detection

    /// True when an interactive Claude Code REPL is running. The discriminator is
    /// a controlling TTY: the REPL owns one (e.g. `ttys000`); the `daemon`,
    /// `bg-pty-host`, `bg-spare` helpers — and our own `claude -p` probe launched
    /// from this GUI app — have none (`??`). Version-agnostic and cheap.
    static func sessionActive() -> Bool {
        guard let out = runCommand("/bin/ps", ["-Ao", "tty=,ucomm="], timeout: 5) else { return false }
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let tty = parts.first.map(String.init),
                  let comm = parts.last.map(String.init) else { continue }
            if comm == "claude", tty != "??", tty != "-", !tty.isEmpty {
                return true
            }
        }
        return false
    }

    // MARK: - Fetch

    /// Run `claude -p "/usage"` and parse the fresh session reading. Returns nil if
    /// `claude` can't be found/run or the output can't be parsed (caller then keeps
    /// the last value). Blocking — call from a detached task.
    static func fetch(now: Date = Date()) -> ProbeResult? {
        guard let claude = resolveClaude() else { return nil }
        try? FileManager.default.createDirectory(at: probeCWD, withIntermediateDirectories: true)
        let out = runCommand(claude, ["-p", "/usage"], cwd: probeCWD, timeout: 25)
        purgeProbeTranscripts()
        removeLegacyProbeDir()
        guard let out else { return nil }
        return parse(out, now: now)
    }

    // MARK: - Parsing

    /// Extract the session line: `Current session: 24% used · resets Jul 28 at 10:29pm (America/Denver)`.
    static func parse(_ output: String, now: Date = Date()) -> ProbeResult? {
        guard let line = output.split(separator: "\n").first(where: { $0.contains("Current session:") })
        else { return nil }
        let s = String(line)
        guard let pctStr = firstMatch(in: s, pattern: #"Current session:\s*(\d+)%"#, group: 1),
              let pct = Double(pctStr) else { return nil }
        return ProbeResult(percent: pct, resetsAt: parseResets(s, now: now), fetchedAt: now)
    }

    /// Parse the reset moment from `… resets Jul 28 at 10:29pm (America/Denver)`.
    /// The parenthetical names the time zone; the year is inferred from `now`
    /// (bumped forward if the parse lands in the past — a Dec→Jan rollover).
    static func parseResets(_ s: String, now: Date = Date()) -> Date? {
        guard var raw = firstMatch(in: s, pattern: #"resets\s+(.+)$"#, group: 1) else { return nil }

        var tz = TimeZone.current
        if let tzName = firstMatch(in: raw, pattern: #"\(([^)]+)\)"#, group: 1) {
            if let z = TimeZone(identifier: tzName) { tz = z }
            raw = raw.replacingOccurrences(of: "(\(tzName))", with: "")
        }
        // "Jul 28 at 10:29pm" → uppercase the meridiem for en_US_POSIX's a-symbol.
        let datePart = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "pm", with: "PM")
            .replacingOccurrences(of: "am", with: "AM")

        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = tz
        fmt.dateFormat = "MMM d yyyy 'at' h:mma"

        let year = Calendar.current.component(.year, from: now)
        // Inject the inferred year after the day: "Jul 28 at …" → "Jul 28 <year> at …".
        func withYear(_ y: Int) -> String { datePart.replacingOccurrences(of: " at ", with: " \(y) at ") }

        guard let d = fmt.date(from: withYear(year)) else { return nil }
        if d < now.addingTimeInterval(-6 * 3600), let next = fmt.date(from: withYear(year + 1)) {
            return next
        }
        return d
    }

    // MARK: - Binary resolution & cleanup

    /// Find the `claude` binary. A Finder-launched app has a stripped PATH, so we
    /// ask a login shell first, then fall back to the usual install locations.
    static func resolveClaude() -> String? {
        if let p = runCommand("/bin/zsh", ["-lc", "command -v claude"], timeout: 5)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !p.isEmpty, FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        for p in ["/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                  NSHomeDirectory() + "/.local/bin/claude"] {
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Remove the isolated probe transcripts so the free `/usage` fetches don't
    /// accumulate throwaway session files. Matching on `probeDirName` catches both
    /// the current cache-dir sessions and any left over from the old `/tmp` path,
    /// since both derive their project-dir name from that same leaf component.
    static func purgeProbeTranscripts() {
        let projects = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects")
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: nil) else { return }
        for d in dirs where d.lastPathComponent.contains(probeDirName) {
            try? FileManager.default.removeItem(at: d)
        }
    }

    /// Drop the pre-Caches `/tmp` working dir. Best-effort and never forced: on a
    /// shared machine it may belong to another user, which is the very hazard the
    /// move to a per-user cache dir fixes.
    private static func removeLegacyProbeDir() {
        try? FileManager.default.removeItem(at: legacyProbeCWD)
    }

    // MARK: - Process helper

    private static func firstMatch(in s: String, pattern: String, group: Int) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range), m.numberOfRanges > group,
              let r = Range(m.range(at: group), in: s) else { return nil }
        return String(s[r])
    }

    /// Run a command, capture stdout, kill it if it overruns `timeout`. Blocking.
    private static func runCommand(_ path: String, _ args: [String],
                                   cwd: URL? = nil, timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env

        do { try p.run() } catch { return nil }

        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()  // blocks until EOF/exit
        p.waitUntilExit()
        killer.cancel()
        return String(data: data, encoding: .utf8)
    }
}
