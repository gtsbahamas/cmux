# Autonomous Fleet Plan 1: Foundation + Subscription Switcher

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** cmux automatically rotates Claude Code sessions across multiple Claude subscriptions when a usage limit (session / weekly / model) is hit, resuming the same conversation on the next account with zero human involvement.

**Architecture:** The cmux app is the sole writer of an account registry (JSON) + per-account token files under Application Support; the `Resources/bin/claude` wrapper reads the active-account pointer + token file at exec time and exports `CLAUDE_CODE_OAUTH_TOKEN`. A screen watcher detects limit banners on thinking panes; a rotation orchestrator marks the account dry, flips the pointer, kills the pane's claude PID, sends `claude --resume <session-id>`, and nudges `continue`. Spec: `docs/superpowers/specs/2026-07-09-autonomous-fleet-design.md` (as amended — see Deviations).

**Tech Stack:** Swift (app + CLI, XCTest via `cmux-unit`), Bash (wrapper), Python (tests_v2 socket tests).

## Spec deviations (evidence-based, approved path)

1. **Tokens are files, not Keychain.** The repo has zero `SecItemAdd`/`SecItemUpdate` code and deliberately migrated OFF Keychain (`SocketControlPasswordStore.migrateLegacyKeychainPasswordIfNeeded`, `Sources/SocketControlSettings.swift:134`). Tokens live at `<AppSupport>/cmux/claude-accounts/<name>.token`, dir `0o700`, file `0o600`, atomic writes — mirroring `SocketControlPasswordStore.savePassword` (`SocketControlSettings.swift:176`).
2. **Wrapper reads files, not the socket.** Active account name in a one-line file `<AppSupport>/cmux/claude-accounts/active`; wrapper does two `cat`s. The app is the only writer (atomic); the wrapper is a reader. No socket timeout path, works even if the app socket is busy.

## Global Constraints (apply to every task)

- **Builds:** compile-check with `xcodebuild -project GhosttyTabs.xcodeproj -scheme cmux -configuration Debug -destination 'platform=macOS' -derivedDataPath /tmp/cmux-fleet-switcher build`. App builds via `./scripts/reload.sh --tag fleet-switcher`. **Never** bare `xcodebuild` without derivedDataPath; never `open` an untagged `cmux DEV.app`.
- **Tests:** never run E2E/UI locally. Unit tests: `xcodebuild -scheme cmux-unit` is safe (no app launch) but prefer CI. tests_v2 python tests run only against a tagged socket (`CMUX_SOCKET=/tmp/cmux-debug-fleet-switcher.sock`).
- **Socket threading policy:** write-style handlers resolve targets off-main then `DispatchQueue.main.async` and return `"OK"` (copy `setAgentState`, `Sources/TerminalController.swift:14844`); read-style handlers may `main.sync` (copy `getAgentState`, `:14874`). No `main.sync` in telemetry hot paths.
- **Socket focus policy:** none of the new commands may change app/window/pane focus.
- **Localization:** every user-facing string via `String(localized:defaultValue:)` with entries in `Resources/Localizable.xcstrings` (en + ja). CLI terminal output is exempt (matches existing CLI).
- **No `SessionSnapshotSchema` changes.** Nothing in this plan touches `Sources/SessionPersistence.swift`.
- **TabItemView latency contract:** if you touch the sidebar row (`Sources/ContentView.swift:11574`), keep `.equatable()` and update the `==` only if new observed inputs are added (this plan adds none — `agentState` is already observed).
- **Local API idiom:** where a step says "match the idiom at `<file:line>`", open that anchor and copy its exact arg-parsing/response conventions (`parseOptions`, `v2Ok`/`v2Error`, `resolveTabIdForSidebarMutation`). The code blocks below are complete in logic; adapt identifier-level details to the local idiom rather than inventing parallel helpers.
- **Commits:** small, per task, message style `feat(fleet): …` / `test(fleet): …`, ending with `Co-Authored-By:` line per repo convention.

---

### Task 1: ClaudeAccountStore — registry, token files, active pointer

**Files:**
- Create: `Sources/ClaudeAccountStore.swift`
- Test: `cmuxTests/ClaudeAccountStoreTests.swift`

**Interfaces:**
- Consumes: `SocketControlPasswordStore` write pattern (`Sources/SocketControlSettings.swift:176-231`) as the reference idiom only.
- Produces (later tasks rely on these exact names):
  ```swift
  enum LimitScope: Hashable, Codable { case session; case week; case model(String) }
  struct ClaudeAccountUsage: Codable, Equatable {
      var sessionPercent: Double?; var weekPercent: Double?
      var perModelPercent: [String: Double]; var fetchedAt: Date
  }
  struct ClaudeAccount: Codable, Equatable {
      var name: String; var order: Int; var addedAt: Date
      var dryUntil: [LimitScope: Date]   // encoded as [String: Date] via LimitScope.key
      var invalid: Bool; var lastUsage: ClaudeAccountUsage?
      func isDry(for scope: LimitScope, now: Date) -> Bool
  }
  final class ClaudeAccountStore {
      init(directoryURL: URL)                       // default: <AppSupport>/cmux/claude-accounts
      static let shared: ClaudeAccountStore
      func accounts() -> [ClaudeAccount]            // sorted by order
      func activeAccountName() -> String?
      func add(name: String, token: String) throws  // validates name [a-z0-9-]{1,40}, unique
      func remove(name: String) throws
      func reorder(names: [String]) throws
      func setActive(name: String) throws           // writes `active` pointer file atomically
      func token(for name: String) -> String?
      func markDry(name: String, scope: LimitScope, until: Date)
      func clearDry(name: String, scope: LimitScope)
      func markInvalid(name: String)
      func updateUsage(name: String, usage: ClaudeAccountUsage)
  }
  ```
- On-disk layout: `registry.json` (the `[ClaudeAccount]` array — **no secrets**), `active` (one line, account name, `0o600`), `<name>.token` (`0o600`). Dir `0o700`. All writes atomic (`.atomic` + `setAttributes`), serialized on a private `DispatchQueue(label: "com.cmuxterm.app.claude-accounts")`. First `add` auto-sets `active`.

- [ ] **Step 1: Write the failing tests** — create `cmuxTests/ClaudeAccountStoreTests.swift` with the repo test header (`import XCTest` + the `#if canImport(cmux_DEV)` block used by `cmuxTests/SocketControlPasswordStoreTests.swift`), a temp-dir store per test (`FileManager.default.temporaryDirectory.appendingPathComponent("fleet-\(UUID())")`, removed in `tearDown`):

```swift
func testAddPersistsRegistryTokenAndActivePointer() throws {
    try store.add(name: "mgobahamas", token: "sk-ant-oat01-AAA")
    XCTAssertEqual(store.accounts().map(\.name), ["mgobahamas"])
    XCTAssertEqual(store.activeAccountName(), "mgobahamas")
    XCTAssertEqual(store.token(for: "mgobahamas"), "sk-ant-oat01-AAA")
    let perms = try FileManager.default.attributesOfItem(
        atPath: dir.appendingPathComponent("mgobahamas.token").path)[.posixPermissions] as? Int
    XCTAssertEqual(perms, 0o600)
}
func testAddRejectsDuplicateAndBadNames() throws {
    try store.add(name: "a1", token: "t")
    XCTAssertThrowsError(try store.add(name: "a1", token: "t2"))
    XCTAssertThrowsError(try store.add(name: "Bad Name!", token: "t"))
}
func testRemoveDeletesTokenAndReassignsActive() throws {
    try store.add(name: "a", token: "t1"); try store.add(name: "b", token: "t2")
    try store.remove(name: "a")
    XCTAssertNil(store.token(for: "a"))
    XCTAssertEqual(store.activeAccountName(), "b")
}
func testDryScopingAndExpiry() throws {
    try store.add(name: "a", token: "t")
    let until = Date().addingTimeInterval(3600)
    store.markDry(name: "a", scope: .session, until: until)
    let acct = store.accounts()[0]
    XCTAssertTrue(acct.isDry(for: .session, now: Date()))
    XCTAssertFalse(acct.isDry(for: .week, now: Date()))
    XCTAssertFalse(acct.isDry(for: .session, now: until.addingTimeInterval(1)))
}
func testRoundTripSurvivesReload() throws {
    try store.add(name: "a", token: "t")
    store.markDry(name: "a", scope: .model("opus"), until: Date().addingTimeInterval(60))
    let store2 = ClaudeAccountStore(directoryURL: dir)
    XCTAssertEqual(store2.accounts(), store.accounts())
}
```

- [ ] **Step 2: Compile-check to verify failure** — run the Global Constraints xcodebuild command. Expected: FAIL (`ClaudeAccountStore` undefined).
- [ ] **Step 3: Implement `Sources/ClaudeAccountStore.swift`** — the full type set from Interfaces. `LimitScope` encodes to a string key (`"session"`, `"week"`, `"model:opus"`) so `dryUntil` serializes as `[String: Date]`. File writes copy the `savePassword` idiom (`SocketControlSettings.swift:176`): create dir with `.posixPermissions: 0o700`, `data.write(to:options:.atomic)`, then `setAttributes([.posixPermissions: 0o600])`. Every public method wraps its body in `queue.sync { }`. Default directory resolves like `defaultPasswordFileURL` (`SocketControlSettings.swift:218`): `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("cmux").appendingPathComponent("claude-accounts")`.
- [ ] **Step 4: Build passes; run unit scheme** — `xcodebuild -scheme cmux-unit -destination 'platform=macOS' -derivedDataPath /tmp/cmux-fleet-switcher test-without-building` is NOT valid here; instead push and let CI run `cmux-unit`, or run `xcodebuild -scheme cmux-unit -derivedDataPath /tmp/cmux-fleet-switcher build` locally for compile assurance. Expected: build OK.
- [ ] **Step 5: Commit** — `git add Sources/ClaudeAccountStore.swift cmuxTests/ClaudeAccountStoreTests.swift && git commit -m "feat(fleet): ClaudeAccountStore — file-backed account registry, token files, active pointer"`

---

### Task 2: Selection policy

**Files:**
- Create: `Sources/ClaudeAccountSelection.swift`
- Test: `cmuxTests/ClaudeAccountSelectionTests.swift`

**Interfaces:**
- Consumes: `ClaudeAccount`, `LimitScope`, `ClaudeAccountUsage` (Task 1).
- Produces:
  ```swift
  enum ClaudeAccountSelection {
      /// Best account for `model` at `now`: not invalid, not dry for .session/.week/.model(model),
      /// max headroom = min(100 - session%, 100 - week%) treating unknown usage as 50% headroom;
      /// tie → lowest `order`. `excluding` removes the account that just hit the limit.
      static func selectNext(from accounts: [ClaudeAccount], model: String,
                             excluding: String?, now: Date) -> ClaudeAccount?
  }
  ```

- [ ] **Step 1: Write failing table tests** in `cmuxTests/ClaudeAccountSelectionTests.swift`. Helper `acct(_ name:order:session:week:dry:invalid:)` builds fixtures. Cases (one test each): picks max headroom; skips excluded; skips session-dry; skips week-dry; skips model-dry only for the matching model; skips invalid; unknown usage treated as 50% headroom (beats an account at 80% used, loses to one at 30% used); expired dry entries are eligible; all dry → nil; tie broken by order.
- [ ] **Step 2: Compile-check** — Expected: FAIL (type undefined).
- [ ] **Step 3: Implement** as a pure function (no I/O, no Date() — `now` injected):

```swift
static func selectNext(from accounts: [ClaudeAccount], model: String,
                       excluding: String?, now: Date) -> ClaudeAccount? {
    func headroom(_ a: ClaudeAccount) -> Double {
        guard let u = a.lastUsage else { return 50 }
        let s = u.sessionPercent.map { 100 - $0 } ?? 50
        let w = u.weekPercent.map { 100 - $0 } ?? 50
        return min(s, w)
    }
    return accounts
        .filter { $0.name != excluding && !$0.invalid }
        .filter { !$0.isDry(for: .session, now: now) && !$0.isDry(for: .week, now: now)
                  && !$0.isDry(for: .model(model), now: now) }
        .sorted { (headroom($0), $1.order) > (headroom($1), $0.order) }  // headroom desc, order asc
        .first
}
```
(If the tuple-sort trick fights the compiler, expand to an explicit comparator — behavior per tests is what matters.)
- [ ] **Step 4: Build passes.**
- [ ] **Step 5: Commit** — `git commit -m "feat(fleet): usage-aware account selection policy"`

---

### Task 3: Socket commands `account.*` (v1 + v2 + capabilities)

**Files:**
- Modify: `Sources/TerminalController.swift` — v1 switch (~`:1815`), v2 switch (~`:2094`), `v2Capabilities()` (`:2535`), new handlers near `setAgentState` (`:14844`).

**Interfaces:**
- Consumes: `ClaudeAccountStore.shared`, `ClaudeAccountSelection` (Tasks 1–2).
- Produces socket methods (v2 names; v1 underscore twins for parity with `agent.state.*`):
  - `account.add {name, token}` → `{ok:true}`; `account.remove {name}`; `account.list {}` → `{accounts:[{name,order,active,invalid,dry:{...},usage:{session,week,fetchedAt}|null}]}` (**never tokens**); `account.reorder {names:[...]}`; `account.switch {name}`; `account.usage.get {name?}`.
- **Secrecy rule:** `account.add` params contain the token — ensure no code path logs v2 params for this method (check `processV2Command` for any dlog of the raw line; if one exists, redact when `method == "account.add"`).

- [ ] **Step 1: Add handler functions** after `getAgentState` (`:14874`), copying its idiom for parsing/response. Handlers are thin: parse → call store (store has its own queue; no main-hop needed since no Workspace/UI state is touched) → return `"OK"`/JSON string. Example shape:

```swift
private func accountAdd(name: String, token: String) -> String {
    do { try ClaudeAccountStore.shared.add(name: name, token: token); return "OK" }
    catch { return "ERROR: \(error.localizedDescription)" }
}
private func accountList() -> String {
    let active = ClaudeAccountStore.shared.activeAccountName()
    let items = ClaudeAccountStore.shared.accounts().map { a -> [String: Any] in
        var d: [String: Any] = ["name": a.name, "order": a.order,
                                "active": a.name == active, "invalid": a.invalid]
        if let u = a.lastUsage {
            d["usage"] = ["session": u.sessionPercent as Any, "week": u.weekPercent as Any,
                          "fetchedAt": ISO8601DateFormatter().string(from: u.fetchedAt)]
        }
        d["dry"] = a.dryUntil.isEmpty ? nil : a.dryUntil.mapKeys { $0.key }  // use LimitScope.key strings
        return d
    }
    // serialize with the same JSON encoder used by v2Ok payloads
    return jsonString(["accounts": items])
}
```
- [ ] **Step 2: Wire v2 cases** in `processV2Command` (~`:2094`), copying the `agent.state.set` adapter shape (read `params`, call handler, wrap in `v2Ok(id:result:)` / `v2Error`). Wire v1 twins (`account_add <name> <token>`, `account_list`, …) in the v1 switch (~`:1815`) reusing the same handlers.
- [ ] **Step 3: Advertise** — add all six method names to the `methods` array in `v2Capabilities()` (`:2542` region).
- [ ] **Step 4: Compile-check** with the tagged xcodebuild. Expected: build OK.
- [ ] **Step 5: Manual round-trip probe** (dev app): `./scripts/reload.sh --tag fleet-switcher --launch`, then from a shell **inside that instance**: `printf '{"id":"1","method":"account.list","params":{}}\n' | nc -U /tmp/cmux-debug-fleet-switcher.sock` → expect `{"id":"1","result":{"accounts":[]}}`.
- [ ] **Step 6: Commit** — `git commit -m "feat(fleet): account.* socket commands (v1+v2) with capabilities listing"`

---

### Task 4: CLI `cmux account` subcommand

**Files:**
- Modify: `CLI/cmux.swift` — dispatch switch (`:1551` region, after `case "float":` at `:1802`), new `runAccountCommand` near `runFloatCommand` (`:8330`).

**Interfaces:**
- Consumes: socket methods from Task 3; `SocketClient.sendV2(method:params:)` (`CLI/cmux.swift:1116`); `printV2Payload` (used at `:8372`).
- Produces user commands: `cmux account add <name> [--token-stdin]`, `list`, `remove <name>`, `reorder <a> <b> …`, `switch <name>`.

- [ ] **Step 1: Implement `runAccountCommand`** copying the `runFloatCommand` dispatch shape (`:8338–8372`). Token input: if `--token-stdin` present or stdin is not a TTY, read one line from stdin; else prompt with echo disabled:

```swift
private func readSecretLine(prompt: String) -> String? {
    FileHandle.standardError.write(Data(prompt.utf8))
    var old = termios(); tcgetattr(STDIN_FILENO, &old)
    var raw = old; raw.c_lflag &= ~tcflag_t(ECHO)
    tcsetattr(STDIN_FILENO, TCSANOW, &raw)
    defer { tcsetattr(STDIN_FILENO, TCSANOW, &old); FileHandle.standardError.write(Data("\n".utf8)) }
    return readLine(strippingNewline: true)
}
```
`add` validates the token is non-empty and starts with `sk-ant-` (warn but allow otherwise), then `client.sendV2(method: "account.add", params: ["name": name, "token": token])`. `list` renders name, active marker `●`/`○`, invalid flag, usage percentages or `usage unknown`, dry scopes with until-times.
- [ ] **Step 2: Add `case "account":`** to the runtime dispatch (`:1551` block) and to the help text where `float` is documented.
- [ ] **Step 3: Compile-check** (tagged). Expected: build OK.
- [ ] **Step 4: Manual probe** against the tagged instance: `echo "sk-ant-oat01-TEST" | /tmp/cmux-cli account add testacct --token-stdin && /tmp/cmux-cli account list` → expect `● testacct` with `usage unknown`. Then `account remove testacct`.
- [ ] **Step 5: Commit** — `git commit -m "feat(fleet): cmux account CLI (add/list/remove/reorder/switch) with echo-off token entry"`

---

### Task 5: Wrapper token injection

**Files:**
- Modify: `Resources/bin/claude` (ships automatically via the pbxproj "Copy CLI" phase — no build-script changes).
- Test: `tests_v2/test_wrapper_token_injection.py` (app-independent; uses a stub `claude`).

**Interfaces:**
- Consumes: on-disk layout from Task 1 (`active` pointer + `<name>.token`).
- Produces env for the real claude: `CLAUDE_CODE_OAUTH_TOKEN`, `CMUX_CLAUDE_ACCOUNT`.

- [ ] **Step 1: Write the failing python test.** Copy the header/`_find_cli_binary` conventions from `tests_v2/test_cli_id_format_defaults.py`, but this test needs no socket: it creates a temp `HOME`-style account dir, a stub `claude` script on PATH that prints `TOKEN=$CLAUDE_CODE_OAUTH_TOKEN ACCT=$CMUX_CLAUDE_ACCOUNT`, and runs the repo wrapper `Resources/bin/claude` with `CMUX_ACCOUNTS_DIR=<tempdir>` and **no** `CMUX_SURFACE_ID` (pass-through path). Cases: (a) pointer+token present → stub prints the token + account name; (b) accounts dir absent → both env vars empty; (c) pointer names a missing token file → both empty (fail-open to normal login).
- [ ] **Step 2: Run it** — `CMUX_SOCKET=/tmp/none python3 tests_v2/test_wrapper_token_injection.py`. Expected: FAIL (wrapper doesn't inject yet).
- [ ] **Step 3: Edit `Resources/bin/claude`.** Insert immediately BEFORE the final exec paths (both the pass-through exec near the top `IN_CMUX==0` branch and the hook-injecting execs at the bottom run through this — place the function above the pass-through check and call it in both branches):

```bash
# --- cmux multi-account token injection (fleet switcher) -------------------
# App is the sole writer of these files; we only read. Absence = no-op.
inject_cmux_account_token() {
    local dir="${CMUX_ACCOUNTS_DIR:-$HOME/Library/Application Support/cmux/claude-accounts}"
    [[ -d "$dir" && -f "$dir/active" ]] || return 0
    local name token
    name="$(head -n1 "$dir/active" 2>/dev/null)" || return 0
    [[ -n "$name" && -f "$dir/$name.token" ]] || return 0
    token="$(head -n1 "$dir/$name.token" 2>/dev/null)" || return 0
    [[ -n "$token" ]] || return 0
    export CLAUDE_CODE_OAUTH_TOKEN="$token"
    export CMUX_CLAUDE_ACCOUNT="$name"
}
inject_cmux_account_token
```
Respect an explicit user override: skip injection when `CLAUDE_CODE_OAUTH_TOKEN` is already set (`[[ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] && return 0` as the first line of the function).
- [ ] **Step 4: Re-run the python test.** Expected: PASS (all three cases).
- [ ] **Step 5: Commit** — `git commit -m "feat(fleet): claude wrapper injects active account token from app-managed files"`

---

### Task 6: Session attribution — app learns session id / surface / account

**Files:**
- Modify: `CLI/cmux.swift` — `runClaudeHook` session-start (`:11552` region) and session-end (`:11721` region).
- Modify: `Sources/TerminalController.swift` — new v1 commands `set_agent_session` / `clear_agent_session` (v1 switch ~`:1815`; handlers near `:14844`).
- Modify: `Sources/Workspace.swift` — new fields near `agentPIDs` (`:5632`).
- Test: extend `tests_v2` in Task 15 (socket round-trip); unit coverage not practical (Workspace is app-bound) — this task's verification is the manual probe in Step 5.

**Interfaces:**
- Consumes: hook parse fields already extracted CLI-side (`ClaudeHookParsedInput.sessionId/.cwd`, `CLI/cmux.swift:319`; env `CMUX_SURFACE_ID`, `CMUX_CLAUDE_ACCOUNT`).
- Produces on `Workspace`:
  ```swift
  struct AgentSessionInfo: Equatable {
      var sessionId: String; var surfaceId: String?; var cwd: String?; var account: String?
  }
  var agentSession: AgentSessionInfo?   // plain var, NOT @Published (no UI reads it)
  ```
  and v1 commands: `set_agent_session <sessionId> --tab=<ws> [--surface=<id>] [--cwd=<path>] [--account=<name>]`, `clear_agent_session --tab=<ws>`.

- [ ] **Step 1: App side.** Add `AgentSessionInfo` + `agentSession` to `Workspace` (near `:5632`; also clear it at the two reset sites `:355` and `:6640` alongside `agentPIDs`). Add handlers copying the `setAgentPID` threading shape (`:14796`: resolve tab off-main → `DispatchQueue.main.async` mutate → return `"OK"`). Wire both v1 cases.
- [ ] **Step 2: CLI side.** In `runClaudeHook` session-start (after the `set_agent_pid` send at `:11588`), send:
  `set_agent_session <sessionId> --tab=<ws> --surface=<surfaceId> --cwd=<cwd> --account=<env CMUX_CLAUDE_ACCOUNT>` (omit empty flags; reuse `sendV1Command`). In session-end (next to `clear_agent_pid` at `:11749`), send `clear_agent_session --tab=<ws>`.
- [ ] **Step 3: Compile-check** (tagged). Expected: build OK.
- [ ] **Step 4: Rebuild + relaunch tagged app** (`./scripts/reload.sh --tag fleet-switcher --launch`).
- [ ] **Step 5: Manual probe.** In the tagged instance run `claude` in a workspace, then from another pane: `printf 'get_agent_state\n' | nc -U /tmp/cmux-debug-fleet-switcher.sock` (sanity) and add a temporary `get_agent_session` if helpful — otherwise verify via debug log `dlog` line added in the handler (`tail -f $(cat /tmp/cmux-last-debug-log-path)` shows `agent.session.set sid=…`). Expected: session id + surface recorded on launch, cleared on exit.
- [ ] **Step 6: Commit** — `git commit -m "feat(fleet): per-workspace agent session attribution (id/surface/cwd/account) via claude-hook"`

---

### Task 7: `limitHit` badge state

**Files:**
- Modify: `Sources/Workspace.swift:118` (enum), `Sources/ContentView.swift:11235` (color map), `Sources/TerminalController.swift:14844` region (`setAgentState` accepts the new raw value).

**Interfaces:**
- Produces: `case limitHit = "limit-hit"` on `AgentActivityState`; badge color `Color(red: 0.9, green: 0.3, blue: 0.1)` (distinct from `.errored` red); accepted by `set_agent_state limit-hit` / `agent.state.set`.

- [ ] **Step 1:** Add the case at `Workspace.swift:123` (after `errored`). `CaseIterable` + `String` raw value means `setAgentState`'s `AgentActivityState(rawValue:)` validation picks it up automatically — verify that's how `:14844` validates; if it uses an explicit allow-list, extend it.
- [ ] **Step 2:** Add the color in `agentStateBadgeColor` (`ContentView.swift:11235`). The badge row's `safeHelp("Agent: \(agentState.rawValue)")` needs no change; do not alter `TabItemView`'s `==`.
- [ ] **Step 3: Compile-check.** Expected: build OK.
- [ ] **Step 4: Manual probe:** `printf 'set_agent_state limit-hit\n' | nc -U /tmp/cmux-debug-fleet-switcher.sock` → sidebar dot turns red-orange; `get_agent_state` returns `limit-hit`.
- [ ] **Step 5: Commit** — `git commit -m "feat(fleet): limitHit agent badge state"`

---

### Task 8: Limit banner patterns + matcher

**Files:**
- Create: `Sources/ClaudeLimitPatterns.swift`
- Test: `cmuxTests/ClaudeLimitPatternsTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct LimitMatch: Equatable {
      var scope: LimitScope           // from Task 1
      var resetsAt: Date?             // parsed when the banner names a reset time
  }
  enum ClaudeLimitPatterns {
      /// Scan (last-lines) terminal text; nil if no limit banner present.
      static func match(in text: String, now: Date, calendar: Calendar) -> LimitMatch?
  }
  ```
- **Drift warning (spec §10.3):** banner wording changes across Claude Code versions. All regexes live in this one file; tests use fixture strings so wording updates are one-file changes.

- [ ] **Step 1: Failing fixture tests.** Cases with realistic banner text (each asserts scope + parsed reset when present):
  - `"You've reached your usage limit · resets at 3am"` → `.session`, resetsAt = next 3am after `now`
  - `"5-hour limit reached ∙ resets 11pm"` → `.session`
  - `"You've reached your weekly usage limit"` → `.week`
  - `"Opus usage limit reached — switching to Sonnet"` / `"Claude Opus 4.8 usage limit reached"` → `.model("opus")`
  - `"approaching your usage limit"` → **nil** (approaching ≠ hit)
  - plain `claude` conversation text mentioning "usage limit" inside a code block the user typed → accept nil-or-match ambiguity by requiring the banner regexes to be line-anchored (`^\s*(?:✗\s*)?You've reached…`) and testing one such negative fixture
  - reset-time forms: `"resets at 3am"`, `"resets 11:30pm"`, `"resets at 3am (America/New_York)"`, `"resets Jul 12"` (day-of-month → that date at 00:00 local)
- [ ] **Step 2: Compile-check → FAIL** (type undefined).
- [ ] **Step 3: Implement** — an ordered array of `(NSRegularExpression, (NSTextCheckingResult) -> LimitMatch?)`; scope precedence model > week > session; time parsing via `DateComponents` against injected `now`/`calendar` (never `Date()` inside — testability).
- [ ] **Step 4: Build passes.**
- [ ] **Step 5: Commit** — `git commit -m "feat(fleet): centralized Claude limit-banner patterns with reset-time parsing"`

---

### Task 9: Screen watcher

**Files:**
- Modify: `Sources/TabManager.swift` — new timer beside `agentPIDSweepTimer` (`:823`, start pattern `:891`, sweep body pattern `:1014`).
- Consumes: `readTerminalTextBase64(terminalPanel:includeScrollback:lineLimit:)` (`Sources/TerminalController.swift:5840`) — the same extractor `read_screen` uses; `ClaudeLimitPatterns` (Task 8).

**Interfaces:**
- Produces: `limitWatchTimer` (2 s, utility queue) and a callback the orchestrator (Task 11) registers: `var onLimitDetected: ((Workspace, LimitMatch) -> Void)?` on `TabManager`.

- [ ] **Step 1: Implement `startLimitWatchTimer()`** copying `startAgentPIDSweepTimer` (`:891`): `DispatchSourceMakeTimerSource(queue: .global(qos: .utility))`, 2 s repeating, cancelled in `deinit` (mirror `:884`). Body:

```swift
private func sweepForLimitBanners() {
    DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        for tab in self.tabs where tab.agentState == .thinking
              && tab.agentPIDs["claude_code"] != nil {
              // Task 11 extends this filter with `&& tab.pendingRotation == nil` —
              // do NOT reference that field here; it does not exist until Task 11.
        // resolve the agent panel by tab.agentSession?.surfaceId (Task 6), fall back to focused terminal panel
            guard let panel = self.terminalPanel(for: tab) else { continue }
            let text = self.controller?.readTerminalText(terminalPanel: panel, lineLimit: 40) ?? ""
            DispatchQueue.global(qos: .utility).async {
                if let match = ClaudeLimitPatterns.match(in: text, now: Date(), calendar: .current) {
                    DispatchQueue.main.async { self.onLimitDetected?(tab, match) }
                }
            }
        }
    }
}
```
The read happens on main (ghostty surface calls are main-bound — same constraint `read_screen`'s `main.sync` respects, `:11274`); regex matching hops off-main. Add a small plain-text convenience `readTerminalText(terminalPanel:lineLimit:)` next to `:5840` that skips the base64 leg. The `self.controller?` reference and `terminalPanel(for:)` resolution are illustrative — wire through whatever reference TabManager actually holds to TerminalController/panels (Global Constraints: match the local idiom; the panel lookup should prefer `tab.agentSession?.surfaceId` from Task 6, falling back to the workspace's focused terminal panel). **Latency guard:** the read is bounded (`lineLimit: 40`), runs at 2 s cadence for panes in `thinking` only, and touches none of the hot paths named in CLAUDE.md.
- [ ] **Step 2: Compile-check.** Expected: build OK.
- [ ] **Step 3: Manual probe:** in the tagged app, `set_agent_state thinking` + `set_agent_pid claude_code <shell pid>` on a workspace, then `printf "You've reached your usage limit · resets at 3am\n"` in that pane; with a temporary `dlog` in `onLimitDetected` confirm detection fires once (`tail -f` the tagged debug log). Remove or keep the `dlog` (DEBUG-wrapped) as preferred.
- [ ] **Step 4: Commit** — `git commit -m "feat(fleet): 2s off-hot-path screen watcher for limit banners on thinking panes"`

---

### Task 10: Usage poller

**Files:**
- Create: `Sources/ClaudeUsageFetcher.swift`
- Test: `cmuxTests/ClaudeUsageFetcherTests.swift` (parsing only — no network in unit tests)
- Modify: `Sources/TabManager.swift` (5-minute timer beside the others)

**Interfaces:**
- Consumes: `ClaudeAccountStore` (tokens, `updateUsage`).
- Produces:
  ```swift
  enum ClaudeUsageFetcher {
      static var endpointURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
      static func parse(_ data: Data, now: Date) -> ClaudeAccountUsage?   // pure, unit-tested
      static func fetch(token: String, completion: @escaping (ClaudeAccountUsage?) -> Void)
  }
  ```

**⚠ Verification gate (spec §10.1 — do this FIRST):** the endpoint is unofficial. Before writing code, probe it manually with a real setup-token (ask Ty for one, or read the active token file on this machine):
`curl -sS -H "Authorization: Bearer $TOKEN" -H "anthropic-beta: oauth-2025-04-20" https://api.anthropic.com/api/oauth/usage | head -c 2000`
- If it returns usage JSON → capture the real shape as the parsing fixture and proceed.
- If it 401s/404s → **skip Steps 3–4's network half**: implement `parse` against a best-guess fixture, make `fetch` return nil always (one TODO-free comment: "endpoint unavailable as of 2026-07; selection degrades per spec §4.3"), and note the degrade in the PR description. Everything downstream already treats usage as optional.

- [ ] **Step 1: Failing parse tests** against the captured (or best-guess) fixture JSON: extracts session/week/per-model percentages; malformed JSON → nil; missing fields → partial struct with nils.
- [ ] **Step 2: Compile-check → FAIL.**
- [ ] **Step 3: Implement.** `fetch` = plain `URLSession.shared.dataTask` with the two headers above, 10 s timeout, any non-200 → nil (and caller `markInvalid` only on 401, in the TabManager glue).
- [ ] **Step 4: TabManager glue:** `startUsagePollTimer()` (5 min, utility queue): for each account, `fetch(token:)` → `updateUsage`; 401 → `markInvalid` **and post a one-time notification** ("Claude account '<name>' token is invalid — re-add it with `cmux account add`", via `TerminalNotificationStore.shared.addNotification`, deduped by only notifying on the false→true invalid transition; spec §6 row 1). Also expose `pollUsageNow()` for the orchestrator (post-rotation refresh) and the `account.usage.get` handler.
- [ ] **Step 5: Build passes. Commit** — `git commit -m "feat(fleet): per-account usage poller with graceful degrade when endpoint unavailable"`

---

### Task 11: Rotation orchestrator

**Files:**
- Create: `Sources/ClaudeRotationOrchestrator.swift`
- Modify: `Sources/TabManager.swift` (own the orchestrator, register `onLimitDetected`), `Sources/Workspace.swift` (add `var pendingRotation: PendingRotation?` near `agentSession`).
- Test: `cmuxTests/ClaudeRotationOrchestratorTests.swift` (state machine with injected effects)

**Interfaces:**
- Consumes: everything from Tasks 1, 2, 6, 7, 8; `Darwin.kill` (precedent `Workspace.swift:3951`); input send via a `sendToPane` closure the app wires to `sendInputWhenReady`-equivalent for the agent panel (`Workspace.swift:957` is private — add an internal method `func sendCommandToAgentPane(_ text: String)` on `Workspace` that resolves the agent panel like Task 9 and calls `sendInputWhenReady(text, to: panel)`); notifications via `TerminalNotificationStore.shared.addNotification` (`Sources/TerminalNotificationStore.swift:894`).
- Produces:
  ```swift
  struct PendingRotation: Equatable {
      enum Phase: Equatable { case killing, awaitingRelaunch, awaitingNudge, parked }
      var phase: Phase; var toAccount: String?; var sessionId: String; var startedAt: Date
  }
  @MainActor final class ClaudeRotationOrchestrator {
      struct Effects {   // injected for tests; production wiring in TabManager
          var kill: (pid_t, Int32) -> Int32          // Darwin.kill
          var isAlive: (pid_t) -> Bool               // kill(pid, 0) == 0
          var send: (Workspace, String) -> Void      // sendCommandToAgentPane
          var notify: (Workspace, String, String) -> Void
          var now: () -> Date
      }
      init(store: ClaudeAccountStore, effects: Effects)
      func handleLimitHit(workspace: Workspace, match: LimitMatch, model: String)
      func handleAgentSessionStarted(workspace: Workspace)   // called from set_agent_session handler
      func handleCapacityRestored()                          // called by usage poller / reset-time timer
  }
  ```

**Rotation sequence (the heart — implement exactly):**
1. Guard: `workspace.pendingRotation == nil`, `workspace.agentSession != nil`, else return (idempotence).
2. `store.markDry(name: currentAccount, scope: match.scope, until: match.resetsAt ?? now + defaultDryInterval)` — `defaultDryInterval`: session → 1 h, week → 6 h, model → 1 h (re-probed by the usage poller / re-detection either way).
3. `selectNext(...)`. **nil →** set `pendingRotation(.parked)`, `workspace.agentState = .limitHit`, notify "All Claude accounts are dry" + earliest reset time, return.
4. `store.setActive(name: next.name)` (atomic pointer flip — new launches anywhere now use it).
5. Set `pendingRotation(.killing, toAccount: next.name, sessionId: session.sessionId)`; `_ = effects.kill(pid, SIGTERM)`.
6. Off-main poll loop (utility queue, 200 ms interval, 5 s cap): when `!isAlive(pid)` → hop to main; if still alive at cap → `kill(pid, SIGKILL)`, continue polling to 8 s total; if *still* alive → abort rotation: notify failure, `agentState = .errored`, clear `pendingRotation`.
7. On death: wait 800 ms (shell repaint), then `effects.send(workspace, "claude --resume \(sessionId)\n")`; phase → `.awaitingRelaunch`, arm a 20 s timeout → on timeout retry the send once (phase note), then fail like step 6's abort.
8. `handleAgentSessionStarted` (fired by the `set_agent_session` handler when the resumed claude registers): if phase == `.awaitingRelaunch` → `effects.send(workspace, "continue\n")` after 1 s, clear `pendingRotation`, `agentState = .thinking`, notify "Rotated <from> → <to> (<scope> limit)". The notification body uses `String(localized:)`.
9. `handleCapacityRestored`: for each workspace with `pendingRotation?.phase == .parked`, re-run `handleLimitHit`-style selection; if an account is now available, resume the kill-already-dead path at step 7 (process is already gone — skip 5–6). Driven by (a) `pollUsageNow` results and (b) a 60 s timer checking `dryUntil` expiries.

- [ ] **Step 1: Failing state-machine tests** with stub `Effects` (recording arrays): happy path (limit → dry-mark → pointer flip → SIGTERM → death → resume sent → session-start → nudge sent → cleared); all-dry parks + notifies; SIGKILL escalation; stuck-process abort; resume-timeout retry-then-abort; parked-recovery resumes; double-detection is idempotent (second `handleLimitHit` no-ops on `pendingRotation != nil`).
- [ ] **Step 2: Compile-check → FAIL.** **Step 3: Implement.** **Step 4: Build + unit scheme compile pass.**
- [ ] **Step 5: Production wiring in TabManager:** instantiate with real effects (`kill: Darwin.kill`, `isAlive: { kill($0, 0) == 0 }`, `send: { $0.sendCommandToAgentPane($1) }`, `notify:` via `TerminalNotificationStore.shared.addNotification(tabId:surfaceId:title:subtitle:body:)`); register as `onLimitDetected`; call `handleAgentSessionStarted` from the Task 6 handler.
- [ ] **Step 6: Commit** — `git commit -m "feat(fleet): rotation orchestrator — dry-mark, pointer flip, kill, resume, nudge, parking"`

---

### Task 12: Power assertion while agents run

**Files:**
- Create: `Sources/AgentPowerAssertion.swift`
- Modify: `Sources/TerminalController.swift` — call sites in `setAgentPID` (`:14796`) / `clearAgentPID` (`:14820`); `Sources/TabManager.swift` — `sweepStaleAgentPIDs` (`:1014`).

**Interfaces:**
- Produces:
  ```swift
  @MainActor final class AgentPowerAssertion {
      static let shared = AgentPowerAssertion()
      func update(hasLiveAgents: Bool)   // begins/ends ProcessInfo activity idempotently
  }
  ```
  Implementation: `ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "cmux agents running")`, token stored; `endActivity` when none. No IOKit.

- [ ] **Step 1: Implement** (15 lines) + call `AgentPowerAssertion.shared.update(hasLiveAgents: anyAgentPIDs)` from the three mutation sites (compute `anyAgentPIDs` = any tab with non-empty `agentPIDs`, on main).
- [ ] **Step 2: Compile-check → OK.**
- [ ] **Step 3: Manual probe:** tagged app, `set_agent_pid claude_code <live pid>` → `pmset -g assertions | grep -i cmux` shows `PreventUserIdleSystemSleep`; `clear_agent_pid` → assertion gone.
- [ ] **Step 4: Commit** — `git commit -m "feat(fleet): hold idle-sleep power assertion while agent PIDs are live"`

---

### Task 13: `debug_simulate_limit` (DEBUG-only live-verification hook)

**Files:**
- Modify: `Sources/TerminalController.swift` — v1 switch, handler wrapped in `#if DEBUG`.

**Interfaces:**
- Produces: `debug_simulate_limit [--tab=<id>] [--scope=session|week|model:opus]` → synthesizes a `LimitMatch` and calls `orchestrator.handleLimitHit` directly, bypassing screen text. Exists so the full rotation path is exercisable without burning real quota (spec §7).

- [ ] **Step 1: Implement** (`#if DEBUG` around case + handler; default scope `session`).
- [ ] **Step 2: Live verification (the payoff — run it):** tagged app with two real accounts added (`cmux account add …` twice; use real setup-tokens), open a workspace, run `claude`, ask it something long, then `printf 'debug_simulate_limit\n' | nc -U /tmp/cmux-debug-fleet-switcher.sock`. Expected observable sequence: claude process dies → `claude --resume …` appears in the pane → conversation continues under the other account (`/status` inside the resumed session shows the other account's email) → `continue` auto-sent → desktop notification "Rotated a → b (session limit)" → `cmux account list` shows the first account dry.
- [ ] **Step 3: Record the verification** (what was observed, exact commands) in the PR body.
- [ ] **Step 4: Commit** — `git commit -m "feat(fleet): DEBUG simulate-limit command for live rotation verification"`

---

### Task 14: tests_v2 socket/CLI tests

**Files:**
- Create: `tests_v2/test_cli_account_lifecycle.py`

**Interfaces:** consumes the Task 3/4 surface via the built CLI (copy `_find_cli_binary` + harness conventions from `tests_v2/test_cli_id_format_defaults.py`; socket from `CMUX_SOCKET`).

- [ ] **Step 1: Write the test:** add (via `--token-stdin`), list (asserts `●` active marker + name), reorder, switch, remove; asserts tokens never appear in `account list` output; cleans up its accounts in `finally`.
- [ ] **Step 2: Run against the tagged instance:** `CMUX_SOCKET=/tmp/cmux-debug-fleet-switcher.sock python3 tests_v2/test_cli_account_lifecycle.py`. Expected: PASS.
- [ ] **Step 3: Commit** — `git commit -m "test(fleet): account lifecycle CLI/socket tests"`

---

### Task 15: Close-out

(The spec was already amended with both deviations when this plan was authored — do not re-amend.)

- [ ] **Step 1: Full tagged build + reload** (`./scripts/reload.sh --tag fleet-switcher`), confirm clean.
- [ ] **Step 2: Push branch, open PR** titled `feat(fleet): automatic Claude subscription switching`, body containing: spec + plan links, the Task 13 live-verification transcript, the usage-endpoint probe result (works / degraded), and CI status. End body with the repo's generated-with line.

---

## Task dependency order

1 → 2 → 3 → 4 → 5 (5 needs only 1's file layout) ; 6, 7, 8 independent after 1 ; 9 needs 7+8 ; 10 needs 1 ; 11 needs 2+6+7+8 (+10 soft) ; 12 independent ; 13 needs 11 ; 14 needs 4 ; 15 last. Suggested execution: 1, 2, 3, 4, 5, 6, 7, 8, 10, 9, 11, 12, 13, 14, 15.

## Explicitly deferred to Plans 2–4 (do not build here)

Decision queue core, capture pipeline, floating overlay channel, Telegram channel, PWA/Supabase relay — spec §5. The orchestrator's queue-item emissions are notifications-only in this plan (spec notes the upgrade path).
