import SwiftUI
import Charts

struct ContentView: View {
    @EnvironmentObject private var store: UsageStore
    @EnvironmentObject private var session: SessionUsageService

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            sessionHero
            weeklySection
            Divider()
            localActivity
            Divider()
            footer
        }
        .padding(14)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Label("Claude Usage", systemImage: "gauge.medium")
                .font(.headline)
            Spacer()
            // Only spin during the very first load, before we've either
            // connected or recorded a read failure. (Explicit parentheses:
            // `&&` binds tighter than `||`, which previously made this stick on.)
            if session.snapshot.fetchedAt == nil && !session.lastReadFailed {
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: Session hero — the main event

    @ViewBuilder
    private var sessionHero: some View {
        if let s = session.snapshot.session {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 16) {
                    RingGauge(fraction: s.fraction, color: s.severity.color)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Session · 5-hour window")
                            .font(.subheadline.weight(.semibold))

                        // Live-ticking countdown to reset.
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "clock").foregroundStyle(.secondary)
                                Text(Fmt.countdown(to: s.resetsAt, now: ctx.date))
                                    .font(.title2.weight(.semibold)).monospacedDigit()
                                Text("until reset").font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        if let reset = s.resetsAt {
                            Text("resets at \(Fmt.clockTime(reset))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(s.capDescription)
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }

                // Full-width bar echoes the ring for an at-a-glance read.
                ProgressView(value: s.fraction).tint(s.severity.color)
            }
            .padding(12)
            .background(s.severity.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) { statusPill.padding(6) }
        } else {
            notConnectedCard
        }
    }

    /// Corner status: "Live" (green) while Claude Code is actively refreshing the
    /// cache, or "as of <time>" once it's gone quiet — so a held value never reads
    /// as real-time. Threshold matches the CLI's own refresh cadence.
    @ViewBuilder
    private var statusPill: some View {
        if let fetched = session.snapshot.fetchedAt {
            let stale = session.snapshot.isStale(threshold: 10 * 60)
            HStack(spacing: 4) {
                Circle()
                    .fill(stale ? Color.secondary : Color.green)
                    .frame(width: 6, height: 6)
                Text(stale ? "as of \(Fmt.clockTime(fetched))" : "Live")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
        }
    }

    private var notConnectedCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("No session usage cached yet", systemImage: "gauge.medium")
                .font(.subheadline.weight(.semibold))
            Text("Run `/usage` in Claude Code once so it caches your session and weekly limits. This widget reads that cache from `~/.claude.json`.")
                .font(.caption).foregroundStyle(.secondary)
            if session.lastReadFailed {
                Text("Couldn't read ~/.claude.json.")
                    .font(.caption2).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Weekly windows (shown only when present)

    @ViewBuilder
    private var weeklySection: some View {
        let weekly = session.snapshot.weekly
        if !weekly.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(weekly) { WindowRow(window: $0) }
            }
        }
    }

    // MARK: Local activity (secondary — estimated from logs)

    private var localActivity: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local activity · estimated from logs")
                .font(.caption).foregroundStyle(.secondary)

            HStack(spacing: 10) {
                StatTile(title: "Today", value: Fmt.usd(store.today.costUSD),
                         sub: "\(Fmt.tokens(store.today.totalTokens)) tok", tint: .accentColor)
                StatTile(title: "Last \(store.windowDays)d", value: Fmt.usd(store.totals.costUSD),
                         sub: "\(Fmt.tokens(store.totals.totalTokens)) tok", tint: .blue)
                StatTile(title: "Requests", value: "\(store.totals.eventCount)",
                         sub: "\(store.windowDays)-day window", tint: .teal)
            }

            Chart(store.days) { day in
                BarMark(
                    x: .value("Day", day.date, unit: .day),
                    y: .value("Cost", day.costUSD)
                )
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(3)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text(Fmt.usd(v)) } }
                }
            }
            .frame(height: 96)

            if !store.models.isEmpty {
                ForEach(store.models.prefix(3)) { m in
                    HStack {
                        Circle().fill(color(for: m.model)).frame(width: 8, height: 8)
                        Text(m.displayName).font(.callout)
                        Spacer()
                        Text(Fmt.tokens(m.totalTokens))
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        Text(Fmt.usd(m.costUSD))
                            .font(.callout).monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text("Usage synced \(Fmt.relative(session.snapshot.fetchedAt))")
                .font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Button("Refresh") {
                Task { await session.refresh(); await store.refresh() }
            }
            .controlSize(.small)
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .controlSize(.small)
        }
    }

    private func color(for model: String) -> Color {
        let m = model.lowercased()
        if m.contains("opus") { return .purple }
        if m.contains("sonnet") { return .blue }
        if m.contains("haiku") { return .green }
        if m.contains("fable") { return .orange }
        return .gray
    }
}

// MARK: - Small components

private struct StatTile: View {
    let title: String
    let value: String
    let sub: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(sub).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}
