import XCTest
@testable import ClaudeUsageWidget

final class SnapshotTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_797_526_616)

    private func cache(percent: Double, fetchedAt: Date?, hasSession: Bool = true) -> SessionUsageSnapshot {
        func window(_ kind: String, primary: Bool) -> UsageWindow {
            UsageWindow(kind: kind, label: kind, percent: percent, severity: .normal,
                        resetsAt: now.addingTimeInterval(3600), limitDollars: nil,
                        usedDollars: nil, remainingDollars: nil, isPrimary: primary)
        }
        let windows = hasSession ? [window("five_hour", primary: true), window("seven_day", primary: false)] : []
        return SessionUsageSnapshot(windows: windows, fetchedAt: fetchedAt)
    }

    private func probe(percent: Double, at date: Date) -> ProbeResult {
        ProbeResult(percent: percent, resetsAt: nil, fetchedAt: date)
    }

    // MARK: Newest reading wins

    func testNewerProbeOverridesCacheAndKeepsItsOtherData() {
        let merged = SessionUsageService.merge(cache(percent: 10, fetchedAt: now.addingTimeInterval(-600)),
                                               live: probe(percent: 50, at: now))
        XCTAssertEqual(merged.session?.percent, 50)
        XCTAssertEqual(merged.session?.resetsAt, now.addingTimeInterval(3600))
        XCTAssertEqual(merged.weekly.first?.percent, 10)
        XCTAssertEqual(merged.fetchedAt, now)
    }

    func testNewerCacheOverridesOldProbe() {
        let merged = SessionUsageService.merge(cache(percent: 60, fetchedAt: now),
                                               live: probe(percent: 5, at: now.addingTimeInterval(-86_400)))
        XCTAssertEqual(merged.session?.percent, 60)
        XCTAssertEqual(merged.fetchedAt, now)
    }

    func testProbeFillsInForMissingCache() {
        let merged = SessionUsageService.merge(cache(percent: 0, fetchedAt: nil, hasSession: false),
                                               live: probe(percent: 3, at: now))
        XCTAssertEqual(merged.session?.percent, 3)
    }

    // MARK: Cache decoding

    func testServerSeverityReachesSessionAndWeeklyWindows() throws {
        let json = """
        {"cachedUsageUtilization": {"fetchedAtMs": 1797526616427, "utilization": {
          "five_hour": {"utilization": 3, "resets_at": "2026-12-17T21:50:00+00:00"},
          "seven_day": {"utilization": 4, "resets_at": "2026-12-21T03:00:00+00:00"},
          "limits": [
            {"kind": "session", "group": "session", "percent": 3, "severity": "warning", "is_active": false},
            {"kind": "weekly_all", "group": "weekly", "percent": 4, "severity": "critical", "is_active": true}
          ]}}}
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(SessionUsageReader.read(url))
        XCTAssertEqual(snapshot.session?.severity, .warning)
        XCTAssertEqual(snapshot.weekly.first?.severity, .critical)
    }

    // MARK: Formatting & pricing

    func testOldTimesShowADate() {
        let tenDaysAgo = now.addingTimeInterval(-10 * 86_400)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        XCTAssertTrue(Fmt.clockTime(tenDaysAgo, now: now).hasPrefix("Dec 7,"))
        XCTAssertFalse(Fmt.clockTime(twoDaysAgo, now: now).contains("Dec"))
    }

    func testPricingPicksTheExactVersion() {
        let expected: [(String, Double, Double)] = [   // model, input, cache read
            ("claude-opus-5-5", 4, 0.20),
            ("claude-opus-5", 5, 0.50),
            ("claude-opus-4-8", 5, 0.50),
            ("claude-opus-4-20250514", 15, 1.50),
            ("claude-sonnet-5-5", 2, 0.10),
            ("claude-sonnet-5", 2, 0.20),
            ("claude-sonnet-4-5-20250929", 3, 0.30),
            ("claude-haiku-5-5", 0.10, 0.01),
            ("claude-haiku-4-5-20251001", 1, 0.10),
            ("claude-3-5-haiku-20241022", 0.80, 0.08),
            ("claude-fable-5-2", 8, 0.20),
            ("claude-fable-5-1[1m]", 10, 0.25),
            ("claude-fable-5", 10, 1.00),
            ("claude-opus-9-9", 4, 0.20),      // unknown version: newest in family
            ("something-else", 3, 0.30),
        ]
        for (model, input, cacheRead) in expected {
            let rate = Pricing.rate(for: model)
            XCTAssertEqual(rate.input, input, model)
            XCTAssertEqual(rate.cacheRead, cacheRead, model)
        }
    }
}
