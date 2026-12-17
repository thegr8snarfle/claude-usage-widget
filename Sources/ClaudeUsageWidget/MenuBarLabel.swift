import SwiftUI

/// Glanceable menu-bar readout: a severity-tinted gauge icon + session usage %.
/// Falls back to today's estimated cost when no session usage is cached yet.
///
/// Kept deliberately NARROW. The menu bar is a shared, space-constrained strip;
/// when it fills up (very easily on notched Macs, or when macOS inserts its own
/// items like the screen-recording "Stop" control) the system HIDES wide
/// third-party status items to reclaim room — and there's no API to opt out. So
/// the reset countdown lives in the popover, not here, and severity rides on the
/// icon color so the readout stays meaningful even at minimum width.
///
/// IMPORTANT: no `TimelineView` here. Driving per-tick updates from a
/// `MenuBarExtra` label makes SwiftUI re-set the status-item image on every
/// tick, which re-triggers `MenuBarExtraHost.requestUpdate` in a tight loop and
/// pins the main thread at ~100% CPU (beachball). Instead this view just renders
/// the current snapshot; `SessionUsageService` republishes as data changes.
struct MenuBarLabel: View {
    @EnvironmentObject private var session: SessionUsageService
    @EnvironmentObject private var store: UsageStore

    var body: some View {
        content
            // Fires when the status item first renders (app launch), so data
            // starts loading even before the popover is ever opened. start() is
            // idempotent, so the popover's onAppear calling it again is a no-op.
            .onAppear {
                store.start()
                session.start()
            }
    }

    @ViewBuilder
    private var content: some View {
        if session.signedOut {
            // The last percentage belongs to a login that has ended — don't show it.
            Image(systemName: "exclamationmark.triangle")
                .accessibilityLabel("Not signed in to Claude Code")
        } else if let s = session.snapshot.session {
            // When the cache is older than the CLI's own refresh cadence, the % may
            // no longer be current (the CLI isn't running) — dim it and drop the
            // severity color so a frozen value never reads as live.
            let stale = session.snapshot.isStale(threshold: 10 * 60)
            let tint = stale ? AnyShapeStyle(.secondary) : AnyShapeStyle(s.severity.color)
            HStack(spacing: 4) {
                Image(systemName: "gauge.medium")
                    .foregroundStyle(tint)
                Text("\(Int(s.percent.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(tint)
            }
            .opacity(stale ? 0.6 : 1)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "gauge.medium")
                Text(Fmt.usd(store.today.costUSD)).monospacedDigit()
            }
        }
    }
}
