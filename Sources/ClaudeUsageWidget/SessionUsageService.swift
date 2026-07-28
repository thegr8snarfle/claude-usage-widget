import Foundation
import Combine

/// Live source of `/usage` session/weekly limits, read from Claude Code's local
/// cache (`~/.claude.json`). It watches the file with a `DispatchSource` so the
/// gauge updates the instant Claude Code rewrites the cache — which happens on
/// its own while a session is active — instead of polling on a fixed tick.
///
/// The widget never fetches usage itself: it only mirrors this cache. So when the
/// CLI is idle the numbers hold at their last value (correct — idle usage doesn't
/// change) and the UI marks them "as of <time>" via `SessionUsageSnapshot.isStale`.
@MainActor
final class SessionUsageService: ObservableObject {
    @Published private(set) var snapshot = SessionUsageSnapshot.empty
    @Published private(set) var lastReadFailed = false

    /// Safety-net re-read cadence. The file-watch is the primary trigger; this
    /// just covers missed vnode events (rare) and keeps "as of" text honest.
    let refreshInterval: TimeInterval = 60

    private let configURL: URL
    private var timer: Timer?
    private var watch: DispatchSourceFileSystemObject?
    private var started = false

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
        armWatch()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        cancelWatch()
        started = false
    }

    func refresh() async {
        let url = configURL
        let result = await Task.detached(priority: .utility) {
            SessionUsageReader.read(url)
        }.value

        if let result {
            snapshot = result
            lastReadFailed = false
        } else {
            lastReadFailed = true
        }
    }

    var isConnected: Bool { snapshot.isConnected }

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
