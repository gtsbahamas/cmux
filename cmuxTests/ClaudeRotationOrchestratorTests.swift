import XCTest
import Foundation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// State-machine tests for `ClaudeRotationOrchestrator`.
///
/// Every timed transition is driven by a `ManualScheduler` virtual clock — no
/// real sleeps. The orchestrator's `Effects.after`/`Effects.now` are wired to
/// the scheduler; `advance(by:)` fires all work due within the window (cascading
/// into work that reschedules itself, e.g. the 200 ms kill-poll loop). Side
/// effects (kills, sends, notifications) are captured in recording arrays and
/// asserted in order.
@MainActor
final class ClaudeRotationOrchestratorTests: XCTestCase {

    // MARK: - Virtual clock

    /// Deterministic scheduler standing in for `DispatchQueue.main.asyncAfter`.
    /// Records `(fireAt, work)`; `advance(by:)` fires due work in time order.
    private final class ManualScheduler {
        private(set) var now: Date
        private var pending: [(seq: Int, fireAt: Date, work: () -> Void)] = []
        private var seq = 0

        init(start: Date = Date(timeIntervalSince1970: 1_000_000)) { self.now = start }

        func after(_ delay: TimeInterval, _ work: @escaping () -> Void) {
            seq += 1
            pending.append((seq, now.addingTimeInterval(max(0, delay)), work))
        }

        /// Advance virtual time by `interval`, firing every work item due at or
        /// before the new time in (fireAt, insertion) order. Work scheduled
        /// during firing that also falls within the window fires too.
        func advance(by interval: TimeInterval) {
            let target = now.addingTimeInterval(interval)
            while true {
                guard let idx = pending.enumerated()
                    .filter({ $0.element.fireAt <= target })
                    .min(by: { lhs, rhs in
                        if lhs.element.fireAt != rhs.element.fireAt {
                            return lhs.element.fireAt < rhs.element.fireAt
                        }
                        return lhs.element.seq < rhs.element.seq
                    })?.offset
                else { break }
                let item = pending.remove(at: idx)
                if item.fireAt > now { now = item.fireAt }
                item.work()
            }
            if target > now { now = target }
        }
    }

    // MARK: - Harness state

    private var dir: URL!
    private var store: ClaudeAccountStore!
    private var scheduler: ManualScheduler!
    private var kills: [(pid_t, Int32)]!
    private var sends: [String]!
    private var notifies: [(String, String)]!
    private var isProcessAlive: Bool!
    private var workspacesProvider: () -> [Workspace] = { [] }
    private var orchestrator: ClaudeRotationOrchestrator!

    private func freshHarness() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("fleet-rot-\(UUID())")
        store = ClaudeAccountStore(directoryURL: dir)
        scheduler = ManualScheduler()
        kills = []
        sends = []
        notifies = []
        isProcessAlive = true
        workspacesProvider = { [] }
        let effects = ClaudeRotationOrchestrator.Effects(
            kill: { pid, sig in self.kills.append((pid, sig)); return 0 },
            isAlive: { _ in self.isProcessAlive },
            send: { _, text in self.sends.append(text) },
            notify: { _, title, body in self.notifies.append((title, body)) },
            now: { self.scheduler.now },
            after: { delay, work in self.scheduler.after(delay, work) },
            workspaces: { self.workspacesProvider() }
        )
        orchestrator = ClaudeRotationOrchestrator(store: store, effects: effects)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
        dir = nil
        store = nil
        scheduler = nil
        orchestrator = nil
        super.tearDown()
    }

    /// A workspace with an attributed agent session and a live agent pid.
    private func makeWorkspace(sessionId: String, account: String, pid: pid_t?) -> Workspace {
        let ws = Workspace()
        ws.agentSession = AgentSessionInfo(sessionId: sessionId, surfaceId: nil, cwd: nil, account: account)
        if let pid { ws.agentPIDs["claude_code"] = pid }
        return ws
    }

    // MARK: - Happy path

    func testHappyPathRotation() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")   // active
        try! store.add(name: "acct-b", token: "t2")
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 4242)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")

        // Step 2: the account that hit the limit is marked dry.
        XCTAssertTrue(store.accounts().first { $0.name == "acct-a" }!.isDry(for: .session, now: scheduler.now))
        // Step 4: active pointer flipped to the next account.
        XCTAssertEqual(store.activeAccountName(), "acct-b")
        // Step 5: SIGTERM sent to the agent pid; killing phase entered.
        XCTAssertEqual(kills.count, 1)
        XCTAssertEqual(kills[0].0, 4242)
        XCTAssertEqual(kills[0].1, SIGTERM)
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)
        XCTAssertTrue(sends.isEmpty)

        // Step 6/7: process dies; resume waits 800 ms for shell repaint.
        isProcessAlive = false
        scheduler.advance(by: 0.2)                     // kill poll detects death
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)
        XCTAssertTrue(sends.isEmpty)

        scheduler.advance(by: 0.8)                     // 800 ms elapsed → resume sent
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingRelaunch)
        XCTAssertEqual(sends, ["claude --resume sess-1\n"])

        // Step 8: resumed session registers → nudge scheduled (1 s).
        orchestrator.handleAgentSessionStarted(workspace: ws)
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingNudge)
        XCTAssertEqual(sends.count, 1)

        scheduler.advance(by: 1.0)                     // nudge fires
        XCTAssertEqual(sends, ["claude --resume sess-1\n", "continue\n"])
        XCTAssertNil(ws.pendingRotation)               // cleared
        XCTAssertEqual(ws.agentState, .thinking)
        XCTAssertEqual(notifies.count, 1)              // "Rotated <from> → <to>"
        XCTAssertTrue(notifies[0].1.contains("acct-a"))
        XCTAssertTrue(notifies[0].1.contains("acct-b"))
    }

    // MARK: - All accounts dry → park

    func testAllAccountsDryParks() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")   // the only account
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 99)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .week, resetsAt: nil), model: "opus")

        XCTAssertEqual(ws.pendingRotation?.phase, .parked)
        XCTAssertEqual(ws.agentState, .limitHit)
        XCTAssertTrue(kills.isEmpty)                   // parking never kills
        XCTAssertEqual(store.activeAccountName(), "acct-a")  // pointer unchanged (nothing to flip to)
        XCTAssertEqual(notifies.count, 1)              // "All Claude accounts are dry"
    }

    // MARK: - SIGKILL escalation

    func testSIGKILLEscalationAfterFiveSeconds() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")
        try! store.add(name: "acct-b", token: "t2")
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 555)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        isProcessAlive = true                          // never dies

        scheduler.advance(by: 5.2)                     // past the 5 s escalation

        XCTAssertEqual(kills.first?.1, SIGTERM)
        XCTAssertTrue(kills.contains { $0.1 == SIGKILL })
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)  // not yet aborted (< 8 s)
        XCTAssertTrue(sends.isEmpty)
    }

    // MARK: - Stuck process → abort

    func testStuckProcessAbortsAfterEightSeconds() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")
        try! store.add(name: "acct-b", token: "t2")
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 777)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        isProcessAlive = true                          // never dies, even after SIGKILL

        scheduler.advance(by: 8.2)                     // past the 8 s abort cap

        XCTAssertNil(ws.pendingRotation)               // rotation cleared
        XCTAssertEqual(ws.agentState, .errored)
        XCTAssertTrue(sends.isEmpty)                   // never resumed
        XCTAssertEqual(notifies.count, 1)              // rotation-failure notification
    }

    // MARK: - Resume timeout → retry once → abort

    func testResumeTimeoutRetriesThenAborts() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")
        try! store.add(name: "acct-b", token: "t2")
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 888)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        isProcessAlive = false
        scheduler.advance(by: 0.2)                     // death
        scheduler.advance(by: 0.8)                     // resume sent (attempt 1)
        XCTAssertEqual(sends, ["claude --resume sess-1\n"])
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingRelaunch)

        // No session ever registers.
        scheduler.advance(by: 20.0)                    // first timeout → retry
        XCTAssertEqual(sends, ["claude --resume sess-1\n", "claude --resume sess-1\n"])
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingRelaunch)

        scheduler.advance(by: 20.0)                    // second timeout → abort
        XCTAssertNil(ws.pendingRotation)
        XCTAssertEqual(ws.agentState, .errored)
        XCTAssertEqual(notifies.count, 1)              // rotation-failure notification
    }

    // MARK: - Parked recovery

    func testParkedRecoveryResumesWhenCapacityReturns() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")   // only account, active
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 321)
        workspacesProvider = { [ws] }

        // All dry → park (no kill).
        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        XCTAssertEqual(ws.pendingRotation?.phase, .parked)
        XCTAssertTrue(kills.isEmpty)

        // Capacity returns: a fresh account appears; the stalled process is gone.
        try! store.add(name: "acct-b", token: "t2")
        ws.agentPIDs["claude_code"] = nil
        isProcessAlive = false

        orchestrator.handleCapacityRestored()
        XCTAssertEqual(store.activeAccountName(), "acct-b")   // pointer flipped
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)
        XCTAssertTrue(kills.isEmpty)                          // no pid → nothing to kill

        scheduler.advance(by: 0.8)                            // shell repaint → resume
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingRelaunch)
        XCTAssertEqual(sends, ["claude --resume sess-1\n"])
    }

    /// Single-account setup: the account hits a limit and parks (dry for 1 h).
    /// After the clock passes its `dryUntil`, capacity-restore must re-pick the
    /// SAME (now-un-dry) account and fully rotate — killing the still-alive
    /// stalled process and resuming. Guards the recovery `excluding: nil`
    /// re-eligibility fix: excluding `fromAccount` would strand this forever.
    func testParkedRecoveryReusesResetOriginalAccount() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")   // the only account
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 321)
        workspacesProvider = { [ws] }

        // Session limit → all dry → park (marks acct-a dry for 1 h; no kill).
        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        XCTAssertEqual(ws.pendingRotation?.phase, .parked)
        XCTAssertTrue(kills.isEmpty)

        // Still dry now → capacity-restore is a no-op (stays parked).
        orchestrator.handleCapacityRestored()
        XCTAssertEqual(ws.pendingRotation?.phase, .parked)
        XCTAssertTrue(kills.isEmpty)

        // Advance past the 1 h session dry interval — acct-a is un-dry again.
        scheduler.advance(by: 3601)
        XCTAssertFalse(store.accounts().first { $0.name == "acct-a" }!.isDry(for: .session, now: scheduler.now))

        // The stalled process is still alive; recovery must SIGTERM + resume it.
        orchestrator.handleCapacityRestored()
        XCTAssertEqual(store.activeAccountName(), "acct-a")   // re-selected the reset account
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)
        XCTAssertEqual(kills.count, 1)
        XCTAssertEqual(kills[0].0, 321)
        XCTAssertEqual(kills[0].1, SIGTERM)

        // Death → resume → session-start → nudge → cleared.
        isProcessAlive = false
        scheduler.advance(by: 0.2)                            // kill poll detects death
        scheduler.advance(by: 0.8)                            // shell repaint → resume
        XCTAssertEqual(ws.pendingRotation?.phase, .awaitingRelaunch)
        XCTAssertEqual(sends, ["claude --resume sess-1\n"])

        orchestrator.handleAgentSessionStarted(workspace: ws)
        scheduler.advance(by: 1.0)                            // nudge
        XCTAssertEqual(sends, ["claude --resume sess-1\n", "continue\n"])
        XCTAssertNil(ws.pendingRotation)
        XCTAssertEqual(ws.agentState, .thinking)
    }

    // MARK: - Idempotence

    func testDoubleDetectionIsIdempotent() {
        freshHarness()
        try! store.add(name: "acct-a", token: "t1")
        try! store.add(name: "acct-b", token: "t2")
        let ws = makeWorkspace(sessionId: "sess-1", account: "acct-a", pid: 4242)
        workspacesProvider = { [ws] }

        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        let killsAfterFirst = kills.count
        let activeAfterFirst = store.activeAccountName()

        // Second detection while a rotation is in flight must no-op.
        orchestrator.handleLimitHit(workspace: ws, match: LimitMatch(scope: .session, resetsAt: nil), model: "opus")
        XCTAssertEqual(kills.count, killsAfterFirst)
        XCTAssertEqual(store.activeAccountName(), activeAfterFirst)
        XCTAssertEqual(ws.pendingRotation?.phase, .killing)
    }
}
