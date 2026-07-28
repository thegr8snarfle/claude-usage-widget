import SwiftUI

/// Glanceable menu-bar readout. Primary: session usage % and time-to-reset
/// (the "running" number the user watches). Falls back to today's estimated
/// cost when no session usage is cached yet.
///
/// IMPORTANT: no `TimelineView` here. Driving per-tick updates from a
/// `MenuBarExtra` label makes SwiftUI re-set the status-item image on every
/// tick, which re-triggers `MenuBarExtraHost.requestUpdate` in a tight loop and
/// pins the main thread at ~100% CPU (beachball). Instead this view just renders
/// the current snapshot; `SessionUsageService` republishes every ~10s, which is
/// plenty for a coarse "2h" / "45m" countdown.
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
        if let s = session.snapshot.session {
            // When the cache is older than the CLI's own refresh cadence, the % may
            // no longer be current (the CLI isn't running) — dim it so a frozen value
            // never reads as live. The countdown stays accurate regardless.
            let stale = session.snapshot.isStale(threshold: 10 * 60)
            HStack(spacing: 4) {
                Image(systemName: "gauge.medium")
                Text("\(Int(s.percent.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(stale ? AnyShapeStyle(.secondary) : AnyShapeStyle(s.severity.color))
                Text("· \(Fmt.countdownShort(to: s.resetsAt, now: Date()))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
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
