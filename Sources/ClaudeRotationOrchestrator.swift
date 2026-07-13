import Foundation
import Darwin

/// Transient rotation state attached to a `Workspace` while the fleet-switcher
/// is mid-rotation. A plain `var` on `Workspace` (not `@Published`) — no UI
/// observes it, so it never triggers a sidebar/latency-sensitive re-render.
///
/// The four phases are the rotation state machine:
/// - `.killing` — pointer flipped, SIGTERM sent, polling for the old process to die
/// - `.awaitingRelaunch` — old process dead, `claude --resume` sent, waiting for
///   the resumed session to register
/// - `.awaitingNudge` — resumed session registered, `continue` scheduled
/// - `.parked` — every account was dry; waiting for capacity to return
struct PendingRotation: Equatable {
    enum Phase: Equatable {
        case killing
        case awaitingRelaunch
        case awaitingNudge
        case parked
    }
    var phase: Phase
    var toAccount: String?
    var sessionId: String
    var startedAt: Date
}

/// The heart of the fleet-switcher: when a workspace's Claude agent hits a usage
/// limit, this orchestrator marks the account dry, flips the active-account
/// pointer, kills the stalled `claude` process, resumes the conversation on the
/// next account, and nudges it to continue.
///
/// All wall-clock timing (the kill-poll cadence, the shell-repaint wait, the
/// nudge delay, the resume timeout) flows through a single injected scheduling
/// seam (`Effects.after`) plus an injected clock (`Effects.now`). In production
/// these wire to `DispatchQueue.main.asyncAfter` and `Date()`; in tests they
/// wire to a manual virtual clock, so every timed transition is exercised
/// deterministically with zero real sleeps.
///
/// **Scheduling-seam note (sanctioned extension of the brief's `Effects`):**
/// the brief's `Effects` (`kill`/`isAlive`/`send`/`notify`/`now`) cannot
/// deterministically unit-test the timed transitions this state machine
/// requires. Per the task's explicit authorization, `Effects` is extended with
/// two members: `after` (the scheduling seam) and `workspaces` (so the
/// zero-argument `handleCapacityRestored()` can enumerate parked workspaces).
/// The seam is kept minimal — one delay-scheduling primitive — and the bounded,
/// non-blocking `kill(pid, 0)` liveness probe runs on the main actor through it
/// rather than requiring a second off-main seam. `kill(pid, 0)` is a cheap,
/// non-blocking syscall (not a CLAUDE.md hot path), and running it on main keeps
/// every transition deterministic under the manual clock.
@MainActor
final class ClaudeRotationOrchestrator {
    struct Effects {
        /// `Darwin.kill(pid, signal)` — sends `signal` to `pid`.
        var kill: (pid_t, Int32) -> Int32
        /// `kill(pid, 0) == 0` — true while the process is still alive.
        var isAlive: (pid_t) -> Bool
        /// Sends input text to the workspace's agent pane (`Workspace.sendCommandToAgentPane`).
        var send: (Workspace, String) -> Void
        /// Posts a user-facing notification `(workspace, title, body)`.
        var notify: (Workspace, String, String) -> Void
        /// The current time. Production: `Date()`. Tests: a virtual clock.
        var now: () -> Date
        /// Sanctioned scheduling seam: runs `work` after `delay`.
        /// Production: `DispatchQueue.main.asyncAfter`. Tests: a virtual clock
        /// that records `(fireAt, work)` and fires via `advance(by:)`.
        var after: (TimeInterval, @escaping () -> Void) -> Void
        /// Enumerates candidate workspaces for capacity-restore.
        /// Production: `{ tabManager.tabs }`. Tests: a fixed array.
        var workspaces: () -> [Workspace]
    }

    // MARK: - Tunables

    /// Default dry interval when a limit banner names no reset time (spec §step 2).
    private static let sessionDryInterval: TimeInterval = 60 * 60      // 1 h
    private static let weekDryInterval: TimeInterval = 6 * 60 * 60     // 6 h
    private static let modelDryInterval: TimeInterval = 60 * 60        // 1 h

    private static let killPollInterval: TimeInterval = 0.2            // 200 ms
    private static let sigkillEscalationAt: TimeInterval = 5.0         // SIGKILL after 5 s
    private static let killAbortAt: TimeInterval = 8.0                 // abort after 8 s
    private static let shellRepaintDelay: TimeInterval = 0.8          // 800 ms
    private static let nudgeDelay: TimeInterval = 1.0                 // 1 s
    private static let resumeTimeout: TimeInterval = 20.0            // 20 s
    /// Total resume commands to send before giving up (initial + one retry).
    private static let maxResumeAttempts = 2

    // MARK: - State

    private let store: ClaudeAccountStore
    private let effects: Effects

    /// Per-rotation bookkeeping that intentionally does NOT live on
    /// `PendingRotation` (kept minimal per the brief). Keyed by workspace id.
    private struct Context {
        var fromAccount: String
        var scope: LimitScope
        var model: String
        var pid: pid_t?
        var killStartedAt: Date?
        var didSIGKILL: Bool
        var resumeAttempts: Int
    }
    private var contexts: [UUID: Context] = [:]

    init(store: ClaudeAccountStore, effects: Effects) {
        self.store = store
        self.effects = effects
    }

    // MARK: - Entry points

    /// Step 1–6. Called when a limit banner is detected in `workspace`'s agent
    /// pane (via `TabManager.onLimitDetected`).
    func handleLimitHit(workspace: Workspace, match: LimitMatch, model: String) {
        // Step 1: idempotence — a rotation already in flight, or no session to
        // resume, means there's nothing to do.
        guard workspace.pendingRotation == nil else { return }
        guard let session = workspace.agentSession else { return }

        let now = effects.now()
        let fromAccount = session.account ?? store.activeAccountName() ?? ""

        // Step 2: mark the account that hit the limit dry BEFORE selecting a
        // replacement (so it can't be re-picked).
        if !fromAccount.isEmpty {
            let until = match.resetsAt ?? now.addingTimeInterval(defaultDryInterval(for: match.scope))
            store.markDry(name: fromAccount, scope: match.scope, until: until)
        }

        // Step 3: pick the next account.
        let next = ClaudeAccountSelection.selectNext(
            from: store.accounts(),
            model: model,
            excluding: fromAccount.isEmpty ? nil : fromAccount,
            now: now
        )

        contexts[workspace.id] = Context(
            fromAccount: fromAccount,
            scope: match.scope,
            model: model,
            pid: workspace.agentPIDs["claude_code"],
            killStartedAt: nil,
            didSIGKILL: false,
            resumeAttempts: 0
        )

        guard let next else {
            // No eligible account — park (do NOT kill; leave the stalled claude
            // alive showing its banner until capacity returns).
            workspace.pendingRotation = PendingRotation(
                phase: .parked,
                toAccount: nil,
                sessionId: session.sessionId,
                startedAt: now
            )
            workspace.agentState = .limitHit
            notifyAllDry(workspace: workspace)
            return
        }

        // Steps 4–6.
        beginRotation(workspace: workspace, to: next.name, sessionId: session.sessionId, now: now)
    }

    /// Step 8. Called from the `set_agent_session` handler once the resumed
    /// `claude` registers its new session.
    func handleAgentSessionStarted(workspace: Workspace) {
        guard let pr = workspace.pendingRotation, pr.phase == .awaitingRelaunch else { return }

        // Advance to `.awaitingNudge` so a duplicate session-start event no-ops.
        var updated = pr
        updated.phase = .awaitingNudge
        workspace.pendingRotation = updated

        effects.after(Self.nudgeDelay) { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            guard let pr = workspace.pendingRotation, pr.phase == .awaitingNudge else { return }
            self.effects.send(workspace, "continue\n")
            let toAccount = pr.toAccount ?? ""
            let fromAccount = self.contexts[workspace.id]?.fromAccount ?? ""
            let scope = self.contexts[workspace.id]?.scope ?? .session
            self.clearRotation(workspace: workspace)
            workspace.agentState = .thinking
            self.notifyRotated(workspace: workspace, from: fromAccount, to: toAccount, scope: scope)
        }
    }

    /// Step 9. Called by the usage poller and a periodic capacity timer. Resumes
    /// any parked workspace for which an account is now available.
    func handleCapacityRestored() {
        let now = effects.now()
        for workspace in effects.workspaces() {
            guard let pr = workspace.pendingRotation, pr.phase == .parked,
                  let ctx = contexts[workspace.id] else { continue }

            // `excluding: nil` here (NOT `ctx.fromAccount`): `selectNext` already
            // filters out dry + invalid accounts, so the original account is only
            // pickable once its `dryUntil` has actually expired — at which point it
            // is legitimately re-eligible. Excluding it would permanently strand a
            // single-account setup: it would never re-pick its own account even
            // after the limit reset, staying parked forever. (The INITIAL rotation
            // in `handleLimitHit` still excludes the just-limited account, which is
            // correct — that account is dry there and we want to rotate away.)
            let next = ClaudeAccountSelection.selectNext(
                from: store.accounts(),
                model: ctx.model,
                excluding: nil,
                now: now
            )
            guard let next else { continue }  // still fully dry — stay parked

            // Re-read the (possibly stale/gone) agent pid before rotating.
            var refreshed = ctx
            refreshed.pid = workspace.agentPIDs["claude_code"]
            contexts[workspace.id] = refreshed

            // Clear the stale limit-hit badge now that we're rotating; the nudge
            // sets `.thinking` once the resumed session is running.
            workspace.agentState = nil
            beginRotation(workspace: workspace, to: next.name, sessionId: pr.sessionId, now: now)
        }
    }

    // MARK: - Rotation body (steps 4–7)

    /// Steps 4–6: flip the active pointer, then either kill the running agent and
    /// poll for its death, or (if the process is already gone) skip straight to
    /// resume.
    private func beginRotation(workspace: Workspace, to toAccount: String, sessionId: String, now: Date) {
        // Step 4: atomic pointer flip.
        do {
            try store.setActive(name: toAccount)
        } catch {
            abortRotation(workspace: workspace, toAccount: toAccount)
            return
        }

        // Step 5: enter the killing phase.
        workspace.pendingRotation = PendingRotation(
            phase: .killing,
            toAccount: toAccount,
            sessionId: sessionId,
            startedAt: now
        )

        guard var ctx = contexts[workspace.id] else { return }
        if let pid = ctx.pid {
            ctx.killStartedAt = now
            ctx.didSIGKILL = false
            contexts[workspace.id] = ctx
            _ = effects.kill(pid, SIGTERM)
            scheduleKillPoll(workspace: workspace, pid: pid)  // step 6
        } else {
            // Process already gone — skip 5–6, go straight to resume (step 7).
            beginResume(workspace: workspace)
        }
    }

    /// Step 6: off-cadence poll loop. Reschedules itself every 200 ms until the
    /// process dies, is SIGKILLed at 5 s, or the rotation is aborted at 8 s.
    private func scheduleKillPoll(workspace: Workspace, pid: pid_t) {
        effects.after(Self.killPollInterval) { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            self.killPollTick(workspace: workspace, pid: pid)
        }
    }

    private func killPollTick(workspace: Workspace, pid: pid_t) {
        // Stop if the rotation moved past killing (cleared/aborted elsewhere).
        guard let pr = workspace.pendingRotation, pr.phase == .killing else { return }

        if !effects.isAlive(pid) {
            beginResume(workspace: workspace)  // step 7
            return
        }

        guard var ctx = contexts[workspace.id], let started = ctx.killStartedAt else {
            scheduleKillPoll(workspace: workspace, pid: pid)
            return
        }

        let elapsed = effects.now().timeIntervalSince(started)
        if elapsed >= Self.killAbortAt {
            // Still alive after SIGKILL + grace — give up.
            abortRotation(workspace: workspace, toAccount: pr.toAccount ?? "")
            return
        }
        if elapsed >= Self.sigkillEscalationAt, !ctx.didSIGKILL {
            _ = effects.kill(pid, SIGKILL)
            ctx.didSIGKILL = true
            contexts[workspace.id] = ctx
        }
        scheduleKillPoll(workspace: workspace, pid: pid)
    }

    /// Step 7: after the old process dies, wait for the shell to repaint, send
    /// `claude --resume <sessionId>`, then arm a resume timeout.
    private func beginResume(workspace: Workspace) {
        guard let pr = workspace.pendingRotation, pr.phase == .killing else { return }
        let sessionId = pr.sessionId
        effects.after(Self.shellRepaintDelay) { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            guard let pr = workspace.pendingRotation, pr.phase == .killing else { return }
            var updated = pr
            updated.phase = .awaitingRelaunch
            workspace.pendingRotation = updated
            if var ctx = self.contexts[workspace.id] {
                ctx.resumeAttempts = 1
                self.contexts[workspace.id] = ctx
            }
            self.effects.send(workspace, "claude --resume \(sessionId)\n")
            self.armResumeTimeout(workspace: workspace)
        }
    }

    /// Step 7 timeout: if the resumed session never registers, retry the resume
    /// once; on the second timeout, abort like step 6.
    private func armResumeTimeout(workspace: Workspace) {
        effects.after(Self.resumeTimeout) { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            guard let pr = workspace.pendingRotation, pr.phase == .awaitingRelaunch,
                  var ctx = self.contexts[workspace.id] else { return }
            if ctx.resumeAttempts < Self.maxResumeAttempts {
                ctx.resumeAttempts += 1
                self.contexts[workspace.id] = ctx
                self.effects.send(workspace, "claude --resume \(pr.sessionId)\n")
                self.armResumeTimeout(workspace: workspace)
            } else {
                self.abortRotation(workspace: workspace, toAccount: pr.toAccount ?? "")
            }
        }
    }

    // MARK: - Terminal transitions

    private func abortRotation(workspace: Workspace, toAccount: String) {
        clearRotation(workspace: workspace)
        workspace.agentState = .errored
        notifyRotationFailed(workspace: workspace, toAccount: toAccount)
    }

    private func clearRotation(workspace: Workspace) {
        workspace.pendingRotation = nil
        contexts.removeValue(forKey: workspace.id)
    }

    private func defaultDryInterval(for scope: LimitScope) -> TimeInterval {
        switch scope {
        case .session: return Self.sessionDryInterval
        case .week: return Self.weekDryInterval
        case .model: return Self.modelDryInterval
        }
    }

    // MARK: - Localized notifications (built at the call site, per the brief)

    private func notifyAllDry(workspace: Workspace) {
        let title = String(
            localized: "notifications.claudeAllAccountsDry.title",
            defaultValue: "All Claude accounts are dry"
        )
        let resetString = earliestResetString()
        let body = String(
            localized: "notifications.claudeAllAccountsDry.body",
            defaultValue: "Every Claude account is rate-limited. Earliest reset: \(resetString)"
        )
        effects.notify(workspace, title, body)
    }

    private func notifyRotated(workspace: Workspace, from: String, to: String, scope: LimitScope) {
        let title = String(
            localized: "notifications.claudeRotated.title",
            defaultValue: "Switched Claude account"
        )
        let scopeName = scopeLabel(scope)
        let body = String(
            localized: "notifications.claudeRotated.body",
            defaultValue: "Rotated \(from) → \(to) (\(scopeName) limit)"
        )
        effects.notify(workspace, title, body)
    }

    private func notifyRotationFailed(workspace: Workspace, toAccount: String) {
        let title = String(
            localized: "notifications.claudeRotationFailed.title",
            defaultValue: "Claude rotation failed"
        )
        let body = String(
            localized: "notifications.claudeRotationFailed.body",
            defaultValue: "Couldn't restart Claude on \(toAccount). The agent is stopped — switch accounts manually with cmux account switch."
        )
        effects.notify(workspace, title, body)
    }

    /// The earliest still-in-future dry-until across all accounts, formatted as a
    /// short local time. Practically always non-nil in the park path (the account
    /// that just hit its limit was marked dry immediately beforehand).
    private func earliestResetString() -> String {
        let now = effects.now()
        let dates = store.accounts().flatMap { $0.dryUntil.values }.filter { $0 > now }
        guard let earliest = dates.min() else {
            return String(
                localized: "notifications.claudeAllAccountsDry.unknownReset",
                defaultValue: "unknown"
            )
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: earliest)
    }

    private func scopeLabel(_ scope: LimitScope) -> String {
        switch scope {
        case .session:
            return String(localized: "fleet.limitScope.session", defaultValue: "session")
        case .week:
            return String(localized: "fleet.limitScope.week", defaultValue: "weekly")
        case .model(let name):
            return name  // a model family name (e.g. "opus") — a proper noun, not localized
        }
    }
}
