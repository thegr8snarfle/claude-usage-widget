import Foundation

/// A fresh, authoritative reading of the session window, obtained by asking the
/// CLI directly instead of waiting for its ~hourly cache write.
struct ProbeResult: Sendable {
    let percent: Double
    let resetsAt: Date?
    let fetchedAt: Date
}

/// What one probe attempt established. `signedOut` is its own case because the CLI
/// reports it as a *success*: `claude -p "/usage"` exits 0 with no session line, so
/// treating "couldn't parse" as one failure leaves a frozen gauge with no explanation.
enum ProbeOutcome: Sendable {
    case usage(ProbeResult)
    /// The CLI itself says nobody is logged in (never, logged out, or login expired).
    case signedOut
    /// Anything else: `claude` missing, timed out, or output we don't recognize.
    case failed
}

/// Actively fetches true `/usage` data by shelling out to `claude -p "/usage"`.
///
/// Why this exists: `~/.claude.json`'s `cachedUsageUtilization` only refreshes
/// when something asks for usage, so a passive cache mirror looks frozen
/// mid-session. `claude -p "/usage"` prints the *current* session number at
/// **zero token cost** (it adds no billable model turn). Recent CLIs also write
/// what they fetched back to the cache; older ones don't, so we parse stdout too.
///
/// To avoid needless process spawns, the timer only probes while a session is
/// active — see `sessionActive()`. Probes ask for no transcript at all; a fixed
/// working directory plus a purge backs that up, so real project dirs stay clean.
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

    /// How long after a session's last status change it still counts as active. Longer
    /// than the probe interval, so a finished turn always gets one closing probe.
    static let recentActivity: TimeInterval = 10 * 60

    /// True when a Claude Code session is working, or was within `recentActivity`.
    /// Prefers the CLI's own session registry, which also sees sessions without a TTY
    /// (IDE-hosted, background) and can tell a busy one from one left open for days.
    /// That registry is undocumented, so a process check stands in when it's unusable.
    static func sessionActive(now: Date = Date()) -> Bool {
        if let active = registryActive(in: sessionsDir, now: now) { return active }
        guard let out = runCommand("/bin/ps", ["-Awwo", "tty=,ucomm=,args="], timeout: 5) else { return false }
        return processListShowsSession(out)
    }

    private static var sessionsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
    }

    private struct SessionEntry: Decodable {
        let pid: Int32
        let status: String
        let statusUpdatedAt: Double?   // epoch milliseconds
    }

    /// Activity according to `~/.claude/sessions/<pid>.json`. Nil means "can't tell":
    /// the directory is missing, or it has entries and none has the shape we expect.
    static func registryActive(in dir: URL, now: Date = Date(),
                               isAlive: (Int32) -> Bool = processIsAlive) -> Bool? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return nil }
        let candidates = files.filter { $0.pathExtension == "json" }
        let entries = candidates.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SessionEntry.self, from: $0) }
        }
        if entries.isEmpty && !candidates.isEmpty { return nil }

        return entries.contains { entry in
            guard isAlive(entry.pid) else { return false }
            if entry.status != "idle" { return true }
            guard let ms = entry.statusUpdatedAt else { return false }
            return now.timeIntervalSince(Date(timeIntervalSince1970: ms / 1000)) < recentActivity
        }
    }

    private static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Fallback: a `claude` process holding a TTY. Helper processes are excluded by
    /// name because the CLI's pre-warmed `bg-spare` workers hold a TTY as well.
    static func processListShowsSession(_ output: String) -> Bool {
        let helpers: Set<Substring> = ["bg-spare", "bg-pty-host", "daemon"]
        return output.split(separator: "\n").contains { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2, parts[1] == "claude", !parts[0].hasPrefix("?"), parts[0] != "-"
            else { return false }
            return helpers.isDisjoint(with: parts.dropFirst(2).prefix(2))
        }
    }

    // MARK: - Fetch

    /// Run `claude -p "/usage"` and parse the fresh session reading. With no session
    /// line in the output, ask the CLI whether anyone is logged in, so the caller can
    /// tell "sign in again" from "keep the last value". Blocking — call from a
    /// detached task.
    static func fetch(now: Date = Date()) -> ProbeOutcome {
        guard let claude = resolveClaude() else { return .failed }
        try? FileManager.default.createDirectory(at: probeCWD, withIntermediateDirectories: true)
        let out = runCommand(claude, ["-p", "/usage", "--no-session-persistence"], cwd: probeCWD, timeout: 25)
        purgeProbeTranscripts()
        removeLegacyProbeDir()
        if let out, let result = parse(out, now: now) { return .usage(result) }

        let status = runCommand(claude, ["auth", "status"], cwd: probeCWD, timeout: 10)
        return status.flatMap(parseLoggedIn) == false ? .signedOut : .failed
    }

    // MARK: - Parsing

    /// `loggedIn` from `claude auth status`; nil when the output isn't that JSON.
    /// Read from the body, not the exit code: a non-zero exit also covers crashes
    /// and unknown options, which must not be reported as "signed out".
    static func parseLoggedIn(_ output: String) -> Bool? {
        struct Status: Decodable { let loggedIn: Bool }
        return try? JSONDecoder().decode(Status.self, from: Data(output.utf8)).loggedIn
    }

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
    /// The CLI drops the minutes on a whole hour (`… at 1pm`), so both shapes are
    /// tried. The parenthetical names the time zone; the year is inferred from `now`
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

        let year = Calendar.current.component(.year, from: now)
        // Inject the inferred year after the day: "Jul 28 at …" → "Jul 28 <year> at …".
        func withYear(_ y: Int) -> String { datePart.replacingOccurrences(of: " at ", with: " \(y) at ") }

        // "10:29pm" and the minute-less "1pm" both appear in the CLI's output.
        for format in ["MMM d yyyy 'at' h:mma", "MMM d yyyy 'at' ha"] {
            fmt.dateFormat = format
            guard let d = fmt.date(from: withYear(year)) else { continue }
            if d < now.addingTimeInterval(-6 * 3600), let next = fmt.date(from: withYear(year + 1)) {
                return next
            }
            return d
        }
        return nil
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
        // Discard rather than pipe: an undrained stderr pipe blocks the child once
        // full. Null stdin so a command can never sit waiting for input.
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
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
