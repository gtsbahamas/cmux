import Foundation

/// Prevents idle system sleep while at least one agent process (Claude Code, etc.)
/// is registered as running in a cmux tab, so an overnight rotation isn't
/// interrupted by the Mac sleeping. Holds a single `ProcessInfo` activity token;
/// `update` is idempotent, so repeated calls with the same state are no-ops.
@MainActor
final class AgentPowerAssertion {
    static let shared = AgentPowerAssertion()

    private var activityToken: NSObjectProtocol?

    private init() {}

    func update(hasLiveAgents: Bool) {
        if hasLiveAgents {
            guard activityToken == nil else { return }
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled],
                reason: "cmux agents running"
            )
        } else if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }
}
