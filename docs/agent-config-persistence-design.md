# Design: persist & relaunch per-workspace launch command/env across restart

**Status:** Ready to build (audited + designed 2026-07-07). Intent capsule
`cmux-agent-config-persistence`. Not yet implemented.

## Premise correction (important)

The capsule was framed as "per-workspace selected model/agent/profile resets to
default on restart" — that is a **Warp** bug (their tracker #11564/#13136).
**cmux has no per-workspace model/agent/profile feature at all.** In this
codebase "agent" = an ephemeral sidebar activity badge (idle/thinking/done),
deliberately wiped on restart (`Sources/Workspace.swift:351-355`). There is
nothing model-shaped to persist.

**Scope decision (Ty, 2026-07-07): persist + relaunch the launch command/env.**
The real gap: the command/env that launches an agent in a workspace (from a
cmux.json surface `command`/`env`, or `initialTerminalCommand`) is one-shot —
typed into the fresh shell at spawn, then forgotten, and **not in the session
snapshot**. So after quit/relaunch a workspace that ran `claude` comes back as a
bare login shell. Goal: on restore, relaunch that command with its env.

## Hard safety constraint (`!` from the capsule)

The session snapshot has **no migration** — `SessionPersistence.swift:381` is a
strict `version == currentVersion else return nil`, and `load` is all-or-nothing
on any decode error (`:376-384`). Bumping `SessionSnapshotSchema.currentVersion`
(currently 1) would **discard every existing user's layout** on first launch of
the new build (the #2306/#2308 upgrade-crash class). Therefore: **additive
OPTIONAL fields only, no version bump** — same pattern as the existing
`floating: SessionFloatingPaneSnapshot?` field (`SessionPersistence.swift:353-354`).

## Exact edit map

1. **Snapshot fields** — `Sources/SessionPersistence.swift:224-227`, add to
   `SessionTerminalPanelSnapshot`:
   ```swift
   var command: String?              // optional -> old files decode, no version bump
   var environment: [String: String]?
   ```

2. **Surface accessors** — `Sources/GhosttyTerminalView.swift`. `TerminalSurface`
   already retains `private let initialCommand: String?` (:3060) and
   `private let initialEnvironmentOverrides: [String:String]` (:3061). Only a
   `debugInitialCommand()` (:3252) exists. Add non-debug accessors, e.g.
   `var persistedLaunchCommand: String? { initialCommand }` and
   `var persistedLaunchEnvironment: [String:String] { initialEnvironmentOverrides }`.

3. **Capture** — `Sources/Workspace.swift:476-479`, in `sessionPanelSnapshot`,
   read the panel's surface accessors into the new snapshot fields (nil/empty
   when it's a plain shell -> behaves exactly as today).

4. **Restore** — `Sources/Workspace.swift`:
   - `newTerminalSurface` (:7696) currently sets
     `initialCommand: remoteTerminalStartupCommand`. Add optional params
     `restoredCommand: String? = nil`, `restoredEnvironmentOverrides: [String:String] = [:]`.
     Precedence: prefer `restoredCommand` when present, else keep the existing
     `remoteTerminalStartupCommand` behavior (do NOT break remote terminals).
     Pass restored env into the `TerminalPanel(initialEnvironmentOverrides:)`
     channel (note current call uses `additionalEnvironment:`; keep both working).
   - `createPanel(from:inPane:)` `.terminal` case (:646-668): pass
     `snapshot.terminal?.command` / `snapshot.terminal?.environment` into
     `newTerminalSurface`.
   - Existing restore already routes `initialCommand` -> `sendInputWhenReady`
     at spawn (`Workspace.swift:874-923`, `TerminalSurface:3874`), so a restored
     command will re-run through the same path — no new execution mechanism.

## cmux.json interaction (don't break)

cmux.json is read-only/user-authored; the app never writes it. A restored
workspace must **not** re-derive its command from cmux.json (which may have moved
or changed) — capture the resolved command/env onto the snapshot itself. cmux.json
semantics are untouched.

## Verification plan

- `=[2]` (upgrade doesn't wipe/crash): unit test — decode a prior-schema fixture
  (a snapshot JSON with no `command`/`environment` keys) and assert it loads with
  those fields nil, no throw; plus a round-trip test (encode with command/env ->
  decode -> fields equal). Both are behavioral, CI-run (repo bans local test runs).
- `=[1]` (set command, quit, relaunch, retained): **live restart** — set a
  workspace's launch command, quit cmux, relaunch, confirm the agent relaunches.
  This must be run manually / on the app; it could not be automated in the
  authoring session (tagged-build sockets reject cross-instance control on
  process-ancestry grounds, and blind UI automation is unsafe near live panes).

## Why banked, not built here

All-users session-persistence blast radius + the `=[1]` live-restart check being
un-automatable in the authoring environment. Build as focused work where the
restart test can actually be run. Investigation + design are complete; this doc
is the cold-build brief.
