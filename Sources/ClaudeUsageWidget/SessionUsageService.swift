import Foundation
import Combine

/// Live source of `/usage` session/weekly limits, read from Claude Code's local
/// cache (`~/.claude.json`). It watches the file with a `DispatchSource` so the
/// gauge updates the instant Claude Code rewrites the cache — which happens on
/// its own while a session is active — instead of polling on a fixed tick.
///
/// Freshness comes from asking the CLI (`runProbe`); whichever of the probe and the
/// cache is newer wins. Between probes the numbers hold at their last value and the
/// UI marks them "as of <time>" via `SessionUsageSnapshot.isStale`.
@MainActor
final class SessionUsageService: ObservableObject {
    @Published private(set) var snapshot = SessionUsageSnapshot.empty
    @Published private(set) var lastReadFailed = false

    /// Latest true session reading from `claude -p "/usage"`, when we have one. It
    /// overrides the cache's session window for as long as it's the newer of the two.
    @Published private(set) var live: ProbeResult?

    /// Who's signed in and on what plan. Nil until the first read completes;
    /// `.unauthenticated` once we know there's no cached login.
    @Published private(set) var account: AccountInfo?

    /// The CLI told us nobody is logged in. Kept apart from `account` because the
    /// profile cached in `~/.claude.json` outlives the login it came from: after a
    /// login expires, that file still describes a signed-in subscriber.
    @Published private(set) var signedOut = false

    /// The last probe got no reading for a reason other than being signed out.
    @Published private(set) var probeFailed = false

    /// Safety-net re-read cadence. The file-watch is the primary trigger; this
    /// just covers missed vnode events (rare) and keeps "as of" text honest.
    let refreshInterval: TimeInterval = 60

    /// How often to actively re-fetch true `/usage` while a CLI session is live.
    /// Free (no billable turn), but the timer still gates on an active session so
    /// nothing is spawned around the clock.
    let probeInterval: TimeInterval = 7 * 60

    /// Minimum spacing between the extra probes that look for a new login.
    private let signInRecheckInterval: TimeInterval = 30

    private let configURL: URL
    private var timer: Timer?
    private var probeTimer: Timer?
    private var watch: DispatchSourceFileSystemObject?
    private var started = false
    private var probing = false
    private var lastProbeFinished: Date?

    init(configURL: URL? = nil) {
        self.configURL = configURL
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude.json")
    }

    /// Idempotent: safe to call from multiple `.onAppear`s (menu-bar label at
    /// launch + popover on open) without stacking timers or duplicate reads.
    func start() {
        guard !started else { return }
        started = true
        Task { await refresh() }
        Task { await runProbe() }   // immediate freshness if a session is already live
        armWatch()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        probeTimer?.invalidate()
        probeTimer = Timer.scheduledTimer(withTimeInterval: probeInterval, repeats: true) { [weak self] _ in
            Task { await self?.runProbe() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        probeTimer?.invalidate()
        probeTimer = nil
        cancelWatch()
        started = false
    }

    /// Ask the CLI for true `/usage`. The timer only does so while a session is
    /// active; `force` skips that gate for moments someone is actually looking (popover
    /// open, Refresh), because claude.ai and the desktop app spend the same plan while
    /// the CLI sits idle. Reentrancy is guarded so an open popover + timer tick can't
    /// overlap two probes.
    func runProbe(force: Bool = false) async {
        guard !probing else { return }
        probing = true
        defer { probing = false }

        if !force {
            let active = await Task.detached(priority: .utility) { UsageProbe.sessionActive() }.value
            guard active else { return }
        }
        let outcome = await Task.detached(priority: .utility) { UsageProbe.fetch() }.value
        lastProbeFinished = Date()

        switch outcome {
        case .usage(let result):
            live = result
            signedOut = false
            probeFailed = false
        case .signedOut:
            live = nil
            signedOut = true
            probeFailed = false
        case .failed:
            probeFailed = true
        }
        await refresh()
    }

    /// While signed out, a config write we didn't cause is the hint that someone ran
    /// `/login`. Comparing against the end of our own last probe keeps the probe's
    /// writes from re-triggering it; the 60s refresh catches a write the spacing skipped.
    private func recheckSignInIfNeeded() {
        guard signedOut, !probing, let last = lastProbeFinished,
              Date().timeIntervalSince(last) > signInRecheckInterval,
              let modified = (try? FileManager.default.attributesOfItem(atPath: configURL.path))?[.modificationDate] as? Date,
              modified > last else { return }
        Task { await runProbe(force: true) }
    }

    func refresh() async {
        let url = configURL
        let result = await Task.detached(priority: .utility) {
            SessionUsageReader.read(url)
        }.value

        // Same file, same watch — so the plan stays current for free.
        if let acct = await Task.detached(priority: .utility, operation: {
            AccountReader.read(url)
        }).value {
            account = signedOut ? .unauthenticated : acct
        } else if signedOut {
            account = .unauthenticated
        }
        recheckSignInIfNeeded()

        if let result {
            let snap = Self.merge(result, live: live)
            snapshot = snap
            lastReadFailed = false
            evaluateAlerts(for: snap.windows)
        } else {
            lastReadFailed = true
            // Cache unreadable, but a live probe can still drive the session hero.
            if let snap = live.map(Self.liveOnlySnapshot) {
                snapshot = snap
                evaluateAlerts(for: snap.windows)
            }
        }
    }

    /// Overlay the probe reading on the cache snapshot: the true session window
    /// replaces the cache's older one, weekly/dollar windows are kept from the cache,
    /// and `fetchedAt` becomes the probe time so the "Live" pill is honest. A cache
    /// fetched since the probe wins outright — otherwise one old probe would mask
    /// every later reading until the next probe succeeds.
    nonisolated static func merge(_ base: SessionUsageSnapshot,
                                  live: ProbeResult?) -> SessionUsageSnapshot {
        guard let live else { return base }
        if base.session != nil, let cached = base.fetchedAt, cached >= live.fetchedAt { return base }
        // Don't synthesize a session window for an account that doesn't have one —
        // that would resurrect the very gauge the reader just decided to hide.
        guard base.supportsSessionWindow else { return base }
        let cachedReset = base.session?.resetsAt
        var windows = base.windows.filter { $0.kind != "five_hour" && !$0.isPrimary }
        windows.insert(sessionWindow(from: live, fallbackResetsAt: cachedReset), at: 0)
        // Overage and the product split come only from the cache — the probe
        // doesn't report them.
        return SessionUsageSnapshot(windows: windows, fetchedAt: live.fetchedAt,
                                    supportsSessionWindow: true,
                                    overage: base.overage,
                                    breakdown: base.breakdown)
    }

    private nonisolated static func liveOnlySnapshot(_ live: ProbeResult) -> SessionUsageSnapshot {
        // A probe that returned a "Current session: N%" line is itself proof the
        // account has a session window, even though the cache was unreadable.
        return SessionUsageSnapshot(windows: [sessionWindow(from: live)],
                                    fetchedAt: live.fetchedAt,
                                    supportsSessionWindow: true)
    }

    /// The probe is authoritative for *percent* only. If it couldn't parse a reset
    /// time (the CLI's wording drifts), keep the cache's — downgrading a known reset
    /// to unknown blanks the countdown, which is worse than a slightly stale time.
    private nonisolated static func sessionWindow(from live: ProbeResult,
                                                  fallbackResetsAt: Date? = nil) -> UsageWindow {
        UsageWindow(
            kind: "five_hour",
            label: "Session · 5-hour window",
            percent: live.percent,
            severity: UsageSeverity.resolve(percent: live.percent, raw: nil),
            resetsAt: live.resetsAt ?? fallbackResetsAt,
            limitDollars: nil, usedDollars: nil, remainingDollars: nil,
            isPrimary: true
        )
    }

    var isConnected: Bool { snapshot.isConnected }

    /// Fire any usage-limit toasts newly crossed by this snapshot. Pure decision
    /// lives in `AlertEvaluator`; here we just read settings, persist fired keys,
    /// and post. Runs on every refresh — cheap, and the fired-key set dedupes.
    private func evaluateAlerts(for windows: [UsageWindow]) {
        // Leftover numbers from an ended login aren't worth a notification.
        guard !signedOut else { return }
        let d = UserDefaults.standard
        guard AlertSettings.enabled(d) else { return }
        let config = AlertConfig(
            tiers: AlertSettings.tiers(d),
            session: AlertSettings.session(d),
            weekly: AlertSettings.weekly(d)
        )
        let (alerts, fired) = AlertEvaluator.evaluate(
            windows: windows,
            config: config,
            alreadyFired: AlertSettings.firedKeys(d)
        )
        AlertSettings.setFiredKeys(fired, d)
        for a in alerts {
            UsageNotifier.shared.post(title: a.title, body: a.body, identifier: a.identifier)
        }
    }

    // MARK: - File watching

    /// Watch the cache file for writes and atomic replaces. Claude Code (and most
    /// editors) replace the file via write-to-temp + rename, which invalidates the
    /// original descriptor — so on delete/rename we re-read, then re-arm on the new
    /// inode after a short delay.
    private func armWatch() {
        cancelWatch()

        let fd = open(configURL.path, O_EVTONLY)
        guard fd >= 0 else {
            // File may not exist yet; the fallback timer will keep retrying and
            // re-arm once a successful read appears.
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            Task { await self.refresh() }
            // On replace/removal the fd is dead — re-arm on the new file.
            if !flags.intersection([.delete, .rename, .revoke]).isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.armWatch()
                }
            }
        }
        // Capture this source's own fd so re-arming never closes a newer one.
        source.setCancelHandler { close(fd) }
        watch = source
        source.resume()
    }

    private func cancelWatch() {
        watch?.cancel()   // cancel handler closes the fd
        watch = nil
    }
}
