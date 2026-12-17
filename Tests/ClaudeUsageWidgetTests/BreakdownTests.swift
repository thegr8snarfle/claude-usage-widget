import XCTest
@testable import ClaudeUsageWidget

final class BreakdownTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_797_531_253)   // 2026-12-17T18:14:13Z

    /// The shape Claude Code 2.1.345 caches, with the breakdown swapped in.
    private func read(breakdown: String?) throws -> SessionUsageSnapshot {
        let field = breakdown.map { ", \"seven_day_breakdown\": \($0)" } ?? ""
        let json = """
        {"cachedUsageUtilization": {"fetchedAtMs": 1797531253925, "utilization": {
          "five_hour": {"utilization": 10, "resets_at": "2026-12-17T21:50:00+00:00"},
          "seven_day": {"utilization": 6, "resets_at": "2026-12-21T03:00:00+00:00"}\(field)}}}
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try XCTUnwrap(SessionUsageReader.read(url))
    }

    private func breakdown(rows: String) -> String {
        """
        {"as_of": "2026-12-17T18:14:13.925378+00:00", "window_started_at": "2026-12-14T03:00:00+00:00",
         "rows": [\(rows)]}
        """
    }

    private let realRows = """
    {"key": "claude_code", "display_name": "Claude Code", "percent": 31, "percent_of_limit": 2},
    {"key": "chat", "display_name": "Chats", "percent": 69, "percent_of_limit": 4},
    {"key": "cowork", "display_name": "Cowork", "percent": 0, "percent_of_limit": 0},
    {"key": "other", "display_name": "Other", "percent": 0, "percent_of_limit": 0}
    """

    func testDecodesRowsInOrderAndHidesUnusedProducts() throws {
        let b = try XCTUnwrap(read(breakdown: breakdown(rows: realRows)).breakdown)
        XCTAssertEqual(b.rows.map(\.key), ["claude_code", "chat", "cowork", "other"])
        XCTAssertEqual(b.visibleRows.map(\.name), ["Claude Code", "Chats"])
        XCTAssertEqual(b.visibleRows.map(\.share), [31, 69])
        XCTAssertEqual(b.visibleRows.map(\.shareOfLimit), [2, 4])
        XCTAssertNotNil(b.asOf)
        XCTAssertNotNil(b.windowStartedAt)
    }

    func testUnknownProductKeepsItsOwnName() throws {
        let rows = realRows + #", {"key": "duet", "display_name": "Duet", "percent": 5}, {"key": "new_thing", "percent": 1}"#
        let b = try XCTUnwrap(read(breakdown: breakdown(rows: rows)).breakdown)
        XCTAssertEqual(b.visibleRows.suffix(2).map(\.name), ["Duet", "new_thing"])
        XCTAssertNil(b.visibleRows.last?.shareOfLimit)
    }

    func testMissingOrMalformedBreakdownLeavesLimitsIntact() throws {
        for bad in [nil, "null", "\"soon\"", "[]", "{}", "{\"rows\": 3}", "{\"rows\": []}",
                    "{\"rows\": [{\"key\": \"chat\", \"percent\": \"lots\"}]}"] {
            let snap = try read(breakdown: bad)
            XCTAssertNil(snap.breakdown, bad ?? "missing")
            XCTAssertEqual(snap.session?.percent, 10, bad ?? "missing")
            XCTAssertEqual(snap.weekly.first?.percent, 6, bad ?? "missing")
        }
    }

    func testOneBadRowDoesNotDropTheOthers() throws {
        let b = try XCTUnwrap(read(breakdown: breakdown(rows: "{\"key\": \"x\"}, " + realRows)).breakdown)
        XCTAssertEqual(b.visibleRows.map(\.key), ["claude_code", "chat"])
    }

    func testBreakdownSurvivesANewerProbe() throws {
        let base = try read(breakdown: breakdown(rows: realRows))
        let merged = SessionUsageService.merge(
            base, live: ProbeResult(percent: 50, resetsAt: nil, fetchedAt: now.addingTimeInterval(600)))
        XCTAssertEqual(merged.session?.percent, 50)
        XCTAssertEqual(merged.breakdown, base.breakdown)
    }

    func testSplitFromAFinishedWeekIsNotCurrent() throws {
        let b = try XCTUnwrap(read(breakdown: breakdown(rows: realRows)).breakdown)
        let start = try XCTUnwrap(b.windowStartedAt)
        XCTAssertTrue(b.isCurrent(now: now))
        XCTAssertFalse(b.isCurrent(now: start.addingTimeInterval(7 * 86_400)))
        XCTAssertFalse(WeeklyBreakdown(asOf: nil, windowStartedAt: nil, rows: b.rows).isCurrent(now: now))
    }

    func testLagIsReportedOnlyWhenNoticeable() {
        let b = WeeklyBreakdown(asOf: now, windowStartedAt: nil, rows: [])
        XCTAssertNil(b.lagTime(behind: now.addingTimeInterval(60)))
        XCTAssertEqual(b.lagTime(behind: now.addingTimeInterval(1200)), now)
    }

    func testSegmentsFillTheStripAndKeepSliversVisible() {
        let widths = WeeklyBreakdown.segmentWidths(shares: [98.9, 1, 0.1], total: 352, gap: 2, minimum: 3)
        XCTAssertEqual(widths.reduce(0, +), 348, accuracy: 0.001)
        XCTAssertEqual(widths[2], 3)
        XCTAssertTrue(widths.allSatisfy { $0 >= 3 })
        XCTAssertEqual(WeeklyBreakdown.segmentWidths(shares: [31], total: 352, gap: 2, minimum: 3), [352])
        XCTAssertEqual(WeeklyBreakdown.segmentWidths(shares: [31, 69], total: 0, gap: 2, minimum: 3), [0, 0])
    }
}
