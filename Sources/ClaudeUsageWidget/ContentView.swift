import SwiftUI
import Charts
import UserNotifications

struct ContentView: View {
    @EnvironmentObject private var store: UsageStore
    @EnvironmentObject private var session: SessionUsageService

    @AppStorage(AlertSettings.Key.enabled) private var alertsEnabled = true
    @AppStorage(AlertSettings.Key.tiersCSV) private var tiersCSV = "80,95"
    @AppStorage(AlertSettings.Key.session) private var alertSession = true
    @AppStorage(AlertSettings.Key.weekly) private var alertWeekly = true
    @State private var alertsExpanded = false
    @State private var notifyDenied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            // Plan-limit instrumentation is meaningless without a subscription, so
            // it collapses entirely when signed out / on API billing. Local activity
            // is log-derived and stays — still true regardless of auth.
            if showsPlanInstrumentation {
                sessionHero
                if session.probeFailed && session.snapshot.supportsSessionWindow { probeFailedLine }
                weeklySection
                overageSection
            } else {
                signedOutCard
            }
            Divider()
            localActivity
            if showsPlanInstrumentation {
                Divider()
                alertsSection
            }
            footer
        }
        .padding(14)
    }

    /// Gauges only make sense on a subscription. While `account` is still nil
    /// (first read in flight) assume yes, so launch doesn't flash the signed-out
    /// card before the profile has been read.
    private var showsPlanInstrumentation: Bool {
        session.account.map(\.isSubscription) ?? true
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Label("Claude Usage", systemImage: "gauge.medium")
                .font(.headline)
            // The plan this account is on — the context every number below is
            // relative to.
            if let account = session.account, let plan = account.planName {
                Text(plan)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }
            Spacer()
            // Only spin during the very first load, before we've either
            // connected or recorded a read failure. (Explicit parentheses:
            // `&&` binds tighter than `||`, which previously made this stick on.)
            if session.snapshot.fetchedAt == nil && !session.lastReadFailed {
                ProgressView().controlSize(.small)
            }
            // Freshness lives here rather than inside the hero, so it stays visible
            // for accounts whose hero is hidden. Meaningless once signed out.
            if !session.signedOut { statusPill }
        }
    }

    // MARK: Session hero — the main event

    @ViewBuilder
    private var sessionHero: some View {
        // Three cases: a real session window; no session window but weekly ones
        // (render those alone rather than claiming "not connected"); or nothing yet.
        if !session.snapshot.supportsSessionWindow {
            if session.snapshot.weekly.isEmpty { notConnectedCard }
        } else if let s = session.snapshot.session {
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
                forecastLine
            }
            .padding(12)
            .background(s.severity.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        } else {
            notConnectedCard
        }
    }

    /// The numbers above are the last good ones; say that a newer read didn't work.
    private var probeFailedLine: some View {
        Label("Couldn't refresh usage — showing the last known values",
              systemImage: "exclamationmark.triangle")
            .font(.caption2).foregroundStyle(.secondary)
    }

    // MARK: Burn-rate forecast

    /// Where the current window is heading at the present rate. Suppressed early
    /// in a window (see `OverageForecast.minimumElapsed`) — an unstable projection
    /// is worse than none. Always labelled an estimate: it's derived from the
    /// average rate so far, not from Anthropic.
    @ViewBuilder
    private var forecastLine: some View {
        if let f = session.snapshot.forecast() {
            HStack(spacing: 4) {
                Image(systemName: f.willExhaust ? "exclamationmark.triangle" : "chart.line.uptrend.xyaxis")
                    .font(.caption2)
                if let out = f.exhaustedAt {
                    Text("At this rate, 100% by \(Fmt.clockTime(out))")
                } else {
                    Text("At this rate, ~\(Int(f.projectedPercent.rounded()))% by reset")
                }
                Text("· estimate").foregroundStyle(.tertiary)
            }
            .font(.caption2)
            .foregroundStyle(f.willExhaust ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
    }

    // MARK: Overage (pay-as-you-go beyond the plan)

    /// Silent for accounts that have never used extra usage — most of them. These
    /// are authoritative dollars from Anthropic, never mixed with the local
    /// log-derived estimates below.
    @ViewBuilder
    private var overageSection: some View {
        if let o = session.snapshot.overage, o.isRelevant {
            HStack(spacing: 6) {
                Image(systemName: o.spendLimitReached ? "exclamationmark.octagon" : "creditcard")
                    .foregroundStyle(o.spendLimitReached ? AnyShapeStyle(.red)
                                                         : AnyShapeStyle(o.severity?.color ?? .secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(o.spendLimitReached ? "Extra usage · limit reached" : "Extra usage")
                        .font(.caption.weight(.medium))
                    if let summary = o.summary {
                        Text(summary).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    } else if !o.isEnabled {
                        Text("Not enabled").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let pct = o.percent {
                    Text("\(Int(pct.rounded()))%")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(o.severity?.color ?? .secondary)
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: Alerts settings

    private var tierSet: Set<Int> { Set(AlertSettings.parseTiers(tiersCSV)) }

    private func toggleTier(_ t: Int) {
        var s = tierSet
        if s.contains(t) { s.remove(t) } else { s.insert(t) }
        tiersCSV = AlertSettings.csv(from: s)
    }

    private func refreshNotifyStatus() {
        guard UsageNotifier.isBundled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let denied = s.authorizationStatus == .denied
            Task { @MainActor in notifyDenied = denied }
        }
    }

    @ViewBuilder
    private var alertsSection: some View {
        DisclosureGroup(isExpanded: $alertsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Enable usage alerts", isOn: $alertsEnabled)
                    .font(.callout)

                if alertsEnabled {
                    Text("Notify when a window crosses")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(AlertSettings.candidateTiers, id: \.self) { tier in
                            let on = tierSet.contains(tier)
                            Button("\(tier)%") { toggleTier(tier) }
                                .buttonStyle(.plain)
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(on ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.12),
                                            in: Capsule())
                                .overlay(Capsule().strokeBorder(on ? Color.accentColor : .clear, lineWidth: 1))
                        }
                    }
                    HStack(spacing: 16) {
                        Toggle("Session", isOn: $alertSession)
                        Toggle("Weekly", isOn: $alertWeekly)
                    }
                    .toggleStyle(.checkbox)
                    .font(.caption)

                    if notifyDenied {
                        Text("Notifications are off — enable them in System Settings › Notifications.")
                            .font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Label("Alerts", systemImage: "bell.badge")
                .font(.subheadline.weight(.semibold))
        }
        .onAppear(perform: refreshNotifyStatus)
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
        infoCard(
            title: "No session usage cached yet",
            icon: "gauge.medium",
            body: "Run `/usage` in Claude Code once so it caches your session and weekly limits. This widget reads that cache from `~/.claude.json`."
        )
    }

    /// Shown when there's no subscription behind the CLI — either nobody is signed
    /// in, or this machine bills through the API/console, which has no session or
    /// weekly windows to display at all.
    @ViewBuilder
    private var signedOutCard: some View {
        if session.account?.auth == .apiOrConsole {
            infoCard(
                title: "API billing — no plan limits",
                icon: "key",
                body: "This machine bills Claude Code through the API/console, which is usage-based and has no 5-hour or weekly windows. Claude Code activity on this Mac is still tracked below."
            )
        } else {
            infoCard(
                title: "Not signed in to Claude Code",
                icon: "person.crop.circle.badge.questionmark",
                body: "Your login may have expired. Run `claude` in a terminal, then `/login`. Once you're signed in, your plan's session and weekly limits show up here."
            )
        }
    }

    private func infoCard(title: String, icon: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
            Text(body)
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
                ForEach(weekly) { window in
                    // The split describes the all-models window only.
                    WindowRow(window: window,
                              breakdown: window.kind == "seven_day" ? session.snapshot.breakdown : nil,
                              readingAt: session.snapshot.fetchedAt)
                }
            }
        }
    }

    // MARK: Local activity (secondary — estimated from logs)

    private var localActivity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Claude Code on this Mac · estimated")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $store.period) {
                    ForEach(UsagePeriod.allCases, id: \.self) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            HStack(spacing: 10) {
                StatTile(title: store.period.tileTitle, value: Fmt.usd(store.totals.costUSD),
                         sub: "\(Fmt.tokens(store.totals.totalTokens)) tok", tint: .accentColor)
                StatTile(title: "Today", value: Fmt.usd(store.today.costUSD),
                         sub: "\(Fmt.tokens(store.today.totalTokens)) tok", tint: .blue)
                StatTile(title: "Requests", value: "\(store.totals.eventCount)",
                         sub: store.period.displayName.lowercased(), tint: .teal)
            }

            Chart(store.days) { day in
                BarMark(
                    x: .value("Bucket", day.date, unit: store.period.bucket),
                    y: .value("Cost", day.costUSD)
                )
                .foregroundStyle(Color.accentColor.gradient)
                .cornerRadius(3)
            }
            .chartXAxis {
                // Axis granularity follows the bucket size, so hourly periods read
                // as clock times and multi-day ones as dates.
                AxisMarks(values: .stride(by: store.period.bucket,
                                          count: store.period.axisStride)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: store.period.bucket == .hour
                                   ? .dateTime.hour()
                                   : .dateTime.day().month(.abbreviated))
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
                Task { await session.runProbe(force: true); await session.refresh(); await store.refresh() }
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
