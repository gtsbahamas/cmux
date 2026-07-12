import XCTest

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

final class ClaudeAccountSelectionTests: XCTestCase {
    /// Fixed reference instant so dry-window math ("expired" vs. "active") is
    /// deterministic across test runs.
    private let now = Date(timeIntervalSince1970: 1_000_000)

    /// Builds a `ClaudeAccount` fixture. Omitting both `session` and `week`
    /// leaves `lastUsage` nil (the "unknown usage" case).
    private func acct(
        _ name: String,
        order: Int,
        session: Double? = nil,
        week: Double? = nil,
        dry: [LimitScope: Date] = [:],
        invalid: Bool = false
    ) -> ClaudeAccount {
        let usage: ClaudeAccountUsage?
        if session == nil && week == nil {
            usage = nil
        } else {
            usage = ClaudeAccountUsage(
                sessionPercent: session,
                weekPercent: week,
                perModelPercent: [:],
                fetchedAt: Date(timeIntervalSince1970: 0)
            )
        }
        return ClaudeAccount(
            name: name,
            order: order,
            addedAt: Date(timeIntervalSince1970: 0),
            dryUntil: dry,
            invalid: invalid,
            lastUsage: usage
        )
    }

    func testPicksMaxHeadroom() {
        let low = acct("low", order: 0, session: 90, week: 10) // headroom = min(10, 90) = 10
        let high = acct("high", order: 1, session: 10, week: 20) // headroom = min(90, 80) = 80
        let picked = ClaudeAccountSelection.selectNext(from: [low, high], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "high")
    }

    func testSkipsExcluded() {
        let a = acct("a", order: 0, session: 10, week: 10) // headroom 90, would win if not excluded
        let b = acct("b", order: 1, session: 50, week: 50) // headroom 50
        let picked = ClaudeAccountSelection.selectNext(from: [a, b], model: "sonnet", excluding: "a", now: now)
        XCTAssertEqual(picked?.name, "b")
    }

    func testSkipsSessionDry() {
        let dryAcct = acct("dry", order: 0, session: 10, week: 10, dry: [.session: now.addingTimeInterval(100)])
        let ok = acct("ok", order: 1, session: 50, week: 50)
        let picked = ClaudeAccountSelection.selectNext(from: [dryAcct, ok], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "ok")
    }

    func testSkipsWeekDry() {
        let dryAcct = acct("dry", order: 0, session: 10, week: 10, dry: [.week: now.addingTimeInterval(100)])
        let ok = acct("ok", order: 1, session: 50, week: 50)
        let picked = ClaudeAccountSelection.selectNext(from: [dryAcct, ok], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "ok")
    }

    func testSkipsModelDryOnlyForMatchingModel() {
        let a = acct("a", order: 0, session: 10, week: 10, dry: [.model("opus"): now.addingTimeInterval(100)])

        let pickedForOpus = ClaudeAccountSelection.selectNext(from: [a], model: "opus", excluding: nil, now: now)
        XCTAssertNil(pickedForOpus)

        let pickedForSonnet = ClaudeAccountSelection.selectNext(from: [a], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(pickedForSonnet?.name, "a")
    }

    func testSkipsInvalid() {
        let bad = acct("bad", order: 0, session: 10, week: 10, invalid: true)
        let ok = acct("ok", order: 1, session: 50, week: 50)
        let picked = ClaudeAccountSelection.selectNext(from: [bad, ok], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "ok")
    }

    func testUnknownUsageTreatedAsFiftyPercentHeadroom() {
        let unknown = acct("unknown", order: 0) // lastUsage nil -> headroom 50
        let heavilyUsed = acct("heavy", order: 1, session: 80, week: 80) // headroom 20

        let pickedVsHeavy = ClaudeAccountSelection.selectNext(
            from: [unknown, heavilyUsed], model: "sonnet", excluding: nil, now: now
        )
        XCTAssertEqual(pickedVsHeavy?.name, "unknown", "50% headroom beats 80%-used (20% headroom)")

        let lightlyUsed = acct("light", order: 1, session: 30, week: 30) // headroom 70
        let pickedVsLight = ClaudeAccountSelection.selectNext(
            from: [unknown, lightlyUsed], model: "sonnet", excluding: nil, now: now
        )
        XCTAssertEqual(pickedVsLight?.name, "light", "50% headroom loses to 30%-used (70% headroom)")
    }

    func testExpiredDryEntriesAreEligible() {
        let a = acct("a", order: 0, session: 10, week: 10, dry: [.session: now.addingTimeInterval(-100)])
        let picked = ClaudeAccountSelection.selectNext(from: [a], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "a")
    }

    func testAllDryReturnsNil() {
        let a = acct("a", order: 0, dry: [.session: now.addingTimeInterval(100)])
        let b = acct("b", order: 1, dry: [.week: now.addingTimeInterval(100)])
        let picked = ClaudeAccountSelection.selectNext(from: [a, b], model: "sonnet", excluding: nil, now: now)
        XCTAssertNil(picked)
    }

    func testTieBrokenByOrder() {
        let a = acct("a", order: 5, session: 50, week: 50) // headroom 50
        let b = acct("b", order: 2, session: 50, week: 50) // headroom 50, lower order
        let picked = ClaudeAccountSelection.selectNext(from: [a, b], model: "sonnet", excluding: nil, now: now)
        XCTAssertEqual(picked?.name, "b")
    }
}
