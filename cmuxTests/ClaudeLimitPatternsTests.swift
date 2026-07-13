import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

final class ClaudeLimitPatternsTests: XCTestCase {
    /// Fixed calendar (UTC) so reset-time math is deterministic regardless
    /// of the test runner's locale/timezone.
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    /// Fixed reference instant: 2026-01-15 10:00 UTC. Chosen so that 3am
    /// (today) has already passed (exercises "next occurrence is tomorrow")
    /// while 11pm/11:30pm (today) has not (exercises "next occurrence is
    /// today").
    private var now: Date {
        date(2026, 1, 15, 10, 0)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = 0
        return calendar.date(from: components)!
    }

    private func match(_ text: String) -> LimitMatch? {
        ClaudeLimitPatterns.match(in: text, now: now, calendar: calendar)
    }

    // MARK: - Scope detection

    func testSessionBannerWithMiddleDotSeparatorAndResetTime() {
        let result = match("You've reached your usage limit · resets at 3am")
        XCTAssertEqual(result?.scope, .session)
        // 3am today (2026-01-15) already passed relative to `now` (10:00),
        // so the next occurrence rolls to 2026-01-16 03:00.
        XCTAssertEqual(result?.resetsAt, date(2026, 1, 16, 3, 0))
    }

    func testFiveHourLimitBannerWithBulletOperatorSeparator() {
        let result = match("5-hour limit reached ∙ resets 11pm")
        XCTAssertEqual(result?.scope, .session)
        // 11pm today has not yet passed relative to `now` (10:00), so the
        // next occurrence stays on 2026-01-15.
        XCTAssertEqual(result?.resetsAt, date(2026, 1, 15, 23, 0))
    }

    func testWeeklyLimitBanner() {
        let result = match("You've reached your weekly usage limit")
        XCTAssertEqual(result?.scope, .week)
        XCTAssertNil(result?.resetsAt)
    }

    func testModelLimitBannerSwitchingPhrasing() {
        let result = match("Opus usage limit reached — switching to Sonnet")
        XCTAssertEqual(result?.scope, .model("opus"))
    }

    func testModelLimitBannerVersionedPhrasing() {
        let result = match("Claude Opus 4.8 usage limit reached")
        XCTAssertEqual(result?.scope, .model("opus"))
    }

    func testApproachingLimitIsNotAHit() {
        XCTAssertNil(match("approaching your usage limit"))
    }

    /// Regression for the drift-warning requirement (spec §10.3): scope
    /// regexes are line-anchored, so a limit-banner phrase embedded mid-line
    /// — e.g. inside a code snippet the user pasted into the conversation —
    /// must NOT be treated as a real banner.
    func testEmbeddedBannerPhraseInsideCodeBlockDoesNotMatch() {
        let text = """
        Assistant: here's the console message our app prints on failure:
            console.log("You've reached your usage limit"); // demo string only
        Assistant: that's just example code, not a real limit banner.
        """
        XCTAssertNil(match(text))
    }

    // MARK: - Reset-time parsing forms

    func testResetTimeFormAtHourOnly() {
        let result = match("You've reached your usage limit · resets at 3am")
        XCTAssertEqual(result?.resetsAt, date(2026, 1, 16, 3, 0))
    }

    func testResetTimeFormWithMinutesNoAt() {
        let result = match("5-hour limit reached ∙ resets 11:30pm")
        XCTAssertEqual(result?.scope, .session)
        XCTAssertEqual(result?.resetsAt, date(2026, 1, 15, 23, 30))
    }

    func testResetTimeFormWithTrailingTimezoneAnnotation() {
        let result = match("You've reached your usage limit · resets at 3am (America/New_York)")
        XCTAssertEqual(result?.scope, .session)
        XCTAssertEqual(result?.resetsAt, date(2026, 1, 16, 3, 0))
    }

    func testResetDateFormMonthDay() {
        let result = match("You've reached your weekly usage limit · resets Jul 12")
        XCTAssertEqual(result?.scope, .week)
        XCTAssertEqual(result?.resetsAt, date(2026, 7, 12, 0, 0))
    }
}
