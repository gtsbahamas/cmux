import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

final class ClaudeUsageFetcherTests: XCTestCase {
    /// Verified 2026-07-12 (spec §10.1) response shape: `limits[]` entries
    /// keyed by `kind`, each carrying a 0-100 `percent`.
    private let fullFixture = """
    {
      "five_hour": { "utilization": 0.42, "resets_at": "2026-07-13T05:00:00Z" },
      "seven_day": { "utilization": 0.18, "resets_at": "2026-07-19T00:00:00Z" },
      "limits": [
        { "kind": "session", "percent": 42, "severity": "normal", "resets_at": "2026-07-13T05:00:00Z", "is_active": true },
        { "kind": "weekly_all", "percent": 18, "severity": "normal", "resets_at": "2026-07-19T00:00:00Z", "is_active": true },
        { "kind": "weekly_scoped", "percent": 63, "severity": "critical", "resets_at": "2026-07-19T00:00:00Z", "is_active": true,
          "scope": { "model": { "display_name": "Claude Opus 4.8" } } }
      ]
    }
    """.data(using: .utf8)!

    func testParsesFullFixtureIntoSessionWeekAndPerModelPercentages() throws {
        let now = Date()
        let usage = try XCTUnwrap(ClaudeUsageFetcher.parse(fullFixture, now: now))
        XCTAssertEqual(usage.sessionPercent, 42)
        XCTAssertEqual(usage.weekPercent, 18)
        XCTAssertEqual(usage.perModelPercent, ["Claude Opus 4.8": 63])
        XCTAssertEqual(usage.fetchedAt, now)
    }

    func testMalformedJSONReturnsNil() {
        let malformed = Data("not json at all {{{".utf8)
        XCTAssertNil(ClaudeUsageFetcher.parse(malformed, now: Date()))
    }

    func testUnexpectedJSONShapeReturnsNil() {
        // Valid JSON, but not an object shaped like the usage response
        // (`limits` is a string, not an array) -> decode fails -> nil.
        let wrongShape = Data(#"{ "limits": "not-an-array" }"#.utf8)
        XCTAssertNil(ClaudeUsageFetcher.parse(wrongShape, now: Date()))
    }

    func testMissingWeeklyAllKindLeavesWeekPercentNilButKeepsSession() throws {
        let missingWeeklyAll = """
        {
          "limits": [
            { "kind": "session", "percent": 42, "severity": "normal", "resets_at": "2026-07-13T05:00:00Z", "is_active": true }
          ]
        }
        """.data(using: .utf8)!
        let usage = try XCTUnwrap(ClaudeUsageFetcher.parse(missingWeeklyAll, now: Date()))
        XCTAssertEqual(usage.sessionPercent, 42)
        XCTAssertNil(usage.weekPercent)
        XCTAssertEqual(usage.perModelPercent, [:])
    }

    func testEmptyLimitsArrayReturnsAllUnknownNonNilResult() throws {
        let emptyLimits = Data(#"{ "limits": [] }"#.utf8)
        let usage = try XCTUnwrap(ClaudeUsageFetcher.parse(emptyLimits, now: Date()))
        XCTAssertNil(usage.sessionPercent)
        XCTAssertNil(usage.weekPercent)
        XCTAssertEqual(usage.perModelPercent, [:])
    }

    func testAbsentLimitsKeyReturnsAllUnknownNonNilResult() throws {
        let absentLimits = Data("{}".utf8)
        let usage = try XCTUnwrap(ClaudeUsageFetcher.parse(absentLimits, now: Date()))
        XCTAssertNil(usage.sessionPercent)
        XCTAssertNil(usage.weekPercent)
        XCTAssertEqual(usage.perModelPercent, [:])
    }
}
