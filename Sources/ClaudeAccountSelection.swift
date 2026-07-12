import Foundation

/// Pure account-selection policy for fleet rotation.
///
/// `selectNext` has no I/O and never reads the wall clock — `now` is always
/// injected by the caller — so it can be exercised deterministically in unit
/// tests and reused unchanged by both the `account.list` socket command and
/// the rotation orchestrator.
enum ClaudeAccountSelection {
    /// Picks the best `ClaudeAccount` to rotate to for `model` at `now`.
    ///
    /// An account is eligible when it is not `excluding` (the account that
    /// just hit its limit), not marked `invalid`, and not dry (per
    /// `ClaudeAccount.isDry(for:now:)`) for `.session`, `.week`, or
    /// `.model(model)`.
    ///
    /// Among eligible accounts, picks the one with the most headroom, where
    /// headroom is `min(100 - sessionPercent, 100 - weekPercent)` and any
    /// usage value that is unknown (nil `lastUsage`, or a nil
    /// `sessionPercent`/`weekPercent` within it) is treated as 50% used
    /// (50% headroom). Ties break on the lowest `order`.
    ///
    /// Returns `nil` when no account is eligible.
    static func selectNext(
        from accounts: [ClaudeAccount],
        model: String,
        excluding: String?,
        now: Date
    ) -> ClaudeAccount? {
        func headroom(_ account: ClaudeAccount) -> Double {
            guard let usage = account.lastUsage else { return 50 }
            let sessionHeadroom = usage.sessionPercent.map { 100 - $0 } ?? 50
            let weekHeadroom = usage.weekPercent.map { 100 - $0 } ?? 50
            return min(sessionHeadroom, weekHeadroom)
        }

        let eligible = accounts
            .filter { $0.name != excluding && !$0.invalid }
            .filter {
                !$0.isDry(for: .session, now: now)
                    && !$0.isDry(for: .week, now: now)
                    && !$0.isDry(for: .model(model), now: now)
            }

        return eligible.max { lhs, rhs in
            let lhsHeadroom = headroom(lhs)
            let rhsHeadroom = headroom(rhs)
            if lhsHeadroom != rhsHeadroom {
                return lhsHeadroom < rhsHeadroom
            }
            // Equal headroom: prefer the lower `order`, so `lhs` "loses" the
            // max-comparison (returns true, meaning lhs sorts before rhs)
            // whenever lhs's order is higher (worse) than rhs's.
            return lhs.order > rhs.order
        }
    }
}
