import XCTest
@testable import ClaudeUsageWidget

final class UsageProbeTests: XCTestCase {

    private let now = ISO8601DateFormatter().date(from: "2026-12-17T16:57:00Z")!

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: `/usage` output (captured from CLI 2.1.345)

    func testParsesCurrentUsageOutput() throws {
        let output = """
        You are currently using your subscription to power your Claude Code usage

        Current session: 3% used · 7m of 5h · resets Dec 17 at 2:50pm (America/Denver)
        Current week (all models): 4% used · day 4 of 7 · resets Dec 20 at 8pm (America/Denver)
        """
        let result = try XCTUnwrap(UsageProbe.parse(output, now: now))
        XCTAssertEqual(result.percent, 3)
        XCTAssertEqual(result.resetsAt, date("2026-12-17T21:50:00Z"))
    }

    func testParsesWholeHourReset() {
        XCTAssertEqual(UsageProbe.parseResets("resets Dec 20 at 8pm (America/Denver)", now: now),
                       date("2026-12-21T03:00:00Z"))
    }

    func testResetRollsIntoNextYear() {
        let newYearsEve = date("2026-12-31T22:00:00Z")
        XCTAssertEqual(UsageProbe.parseResets("resets Jan 1 at 1am (UTC)", now: newYearsEve),
                       date("2027-01-01T01:00:00Z"))
    }

    func testSignedOutOutputHasNoReading() {
        let output = """
        Estimated cost:        $0.0000
        Total duration (API):  0s
        Usage:                 0 input, 0 output, 0 cache read, 0 cache write
        """
        XCTAssertNil(UsageProbe.parse(output, now: now))
    }

    func testParsesLoginStatus() {
        XCTAssertEqual(UsageProbe.parseLoggedIn(#"{"loggedIn": false, "authMethod": "none", "loginExpiresAt": null}"#), false)
        XCTAssertEqual(UsageProbe.parseLoggedIn(#"{"loggedIn": true, "authMethod": "claude.ai"}"#), true)
        XCTAssertNil(UsageProbe.parseLoggedIn("error: unknown command 'auth'"))
        XCTAssertNil(UsageProbe.parseLoggedIn(""))
    }

    // MARK: Activity check

    /// Writes one registry file per entry and returns the directory.
    private func registry(_ entries: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for (i, entry) in entries.enumerated() {
            try entry.write(to: dir.appendingPathComponent("\(i).json"), atomically: true, encoding: .utf8)
        }
        return dir
    }

    private func entry(_ status: String, minutesAgo: Double) -> String {
        let ms = Int((now.timeIntervalSince1970 - minutesAgo * 60) * 1000)
        return #"{"pid": 42, "kind": "interactive", "status": "\#(status)", "statusUpdatedAt": \#(ms)}"#
    }

    private func active(_ entries: [String], alive: Bool = true) throws -> Bool? {
        UsageProbe.registryActive(in: try registry(entries), now: now, isAlive: { _ in alive })
    }

    func testRegistryActivity() throws {
        XCTAssertEqual(try active([entry("busy", minutesAgo: 60)]), true)
        XCTAssertEqual(try active([entry("idle", minutesAgo: 5)]), true)
        XCTAssertEqual(try active([entry("idle", minutesAgo: 60 * 24 * 10)]), false)
        XCTAssertEqual(try active([entry("busy", minutesAgo: 1)], alive: false), false)
        XCTAssertEqual(try active([]), false)
        XCTAssertEqual(try active(["not json", entry("busy", minutesAgo: 1)]), true)
    }

    func testUnusableRegistryIsUnknownRatherThanIdle() throws {
        XCTAssertNil(try active([#"{"process": 42}"#]))
        XCTAssertNil(UsageProbe.registryActive(in: URL(fileURLWithPath: "/nonexistent/sessions"), now: now))
    }

    func testProcessListFallback() {
        XCTAssertTrue(UsageProbe.processListShowsSession("ttys000  claude           claude\n"))
        XCTAssertFalse(UsageProbe.processListShowsSession("""
        ??       claude           /opt/homebrew/bin/claude daemon run --origin transient
        ??       Claude Helper    /Applications/Claude.app/Contents/MacOS/Claude Helper
        ttys002  claude           claude bg-spare --bg-spare /tmp/x.sock
        ttys003  zsh              -zsh
        """))
    }
}
