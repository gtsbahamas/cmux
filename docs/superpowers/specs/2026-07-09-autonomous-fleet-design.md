# Autonomous Fleet: subscription switching + cross-project decision queue

**Status:** Approved design (Ty, 2026-07-09). Not yet implemented.
**Scope:** Two subsystems on shared plumbing, one spec by explicit user choice:
1. **Subscription switcher** — keep agents fueled: rotate between Claude
   subscriptions automatically when usage limits hit.
2. **Decision queue** — keep agents unblocked: aggregate every pending decision
   from every workspace and deliver it to Ty wherever he is (overlay, Telegram,
   PWA), with remote answering.

The problem, in the user's words: "I seem to be the middle man, slowing things
down … I would like a [queue] from all the different projects so I don't have
to keep switching between them to make decisions" and "I don't want to be stuck
in front of my MacBook … my MacBook will be open … I need a way for you to push
the [queue] to me."

---

## 1. Decision log

| # | Decision | Choice | Decider |
|---|----------|--------|---------|
| 1 | Auth mechanism | Long-lived OAuth tokens (`claude setup-token`) injected via `CLAUDE_CODE_OAUTH_TOKEN` ("approach B"). One shared `~/.claude`; no per-account `CLAUDE_CONFIG_DIR`, no keychain-item swapping. | Ty |
| 2 | Mid-task limit behavior | Fully automatic: kill session → swap token → `--resume <session-id>` → auto-send `continue`. | Ty |
| 3 | Model-specific limit | Rotate account, keep model (never silently downgrade). | Ty |
| 4 | Account management | CLI-first: `cmux account add/list/remove/reorder/switch`. Tokens as 0o600 App Support files (amended from Keychain — see §4.1); registry file has no secrets. | Ty (CLI-first); amendment per repo precedent |
| 5 | Rotation selection | Usage-aware (poll per-account usage); degrade to next-in-order-skipping-dry if the endpoint is unavailable. | Ty |
| 6 | Spec structure | One combined spec for both subsystems. | Ty |
| 7 | Local queue UI | Floating overlay panel (rides `feat/floating-overlay-panes` infra), hotkey toggle, sidebar count badge. | Ty ("floating bar is fine") |
| 8 | Remote channels | **Both** Telegram and PWA in v1, on a pluggable channel abstraction. | Ty |
| 9 | PWA relay | Ty's Supabase project (realtime) + Vercel-hosted PWA. Chosen because it is the home stack and decision content already transits Telegram's servers today. | Claude (stated, veto-able; design approved with it) |
| 10 | Push policy | Blocking items push to phone immediately; non-blocking items accumulate silently. | Ty |
| 11 | Bot identity | Dedicated cmux bot (bring-your-own token), not the personal Japie bot. | Ty |

## 2. Verified facts (2026-07-09, this machine)

- Claude Code login is a single macOS Keychain item (service
  `Claude Code-credentials`, acct `tywells`); every `/login` overwrites it.
  No `~/.claude/.credentials.json` on macOS.
- Claude Code **2.1.205** references `CLAUDE_CODE_OAUTH_TOKEN` (66 hits in the
  binary) and ships `claude setup-token` ("will create a new OAuth token which
  you can use instead"). Ty confirms long-lived tokens work — he already uses
  one elsewhere.
- A fresh `CLAUDE_CONFIG_DIR` is **not logged in** (verified empirically with a
  `-p` call) — login state is per config dir, which is why approach B keeps one
  shared `~/.claude` and swaps only the env token.
- The cmux wrapper (`/Applications/cmux.app/Contents/Resources/bin/claude`)
  already: generates `--session-id` per launch, injects six hooks
  (SessionStart, Stop, SessionEnd, Notification, UserPromptSubmit, PreToolUse →
  `cmux claude-hook <event>`), exports `CMUX_CLAUDE_PID`, and passes through
  `mcp|config|api-key` subcommands untouched. It skips `--session-id`
  injection when the user passes `--resume/--continue` — which the rotation
  path relies on.
- Agent-state badges exist (commit `ffe07228`): `AgentActivityState` =
  idle | thinking | awaiting-input | done | errored, per-workspace, with v1/v2
  socket get/set.
- `docs/agent-config-persistence-design.md`: session-snapshot schema has **no
  migration** — additive-optional fields only. This design deliberately avoids
  the snapshot entirely (see §3).

## 3. Shared foundation

**Session registry (new, app-side).** Map of live agent sessions:
`workspace → pane → {sessionId, pid, account, cwd, transcriptPath, state}`.
Populated from the SessionStart hook (payload carries session id + cwd; the
hook handler reports its surface/pane context) plus the existing
`set_agent_pid` path. Transcript path is derived from cwd + session id
(`~/.claude/projects/<munged-cwd>/<session-id>.jsonl`).

**Badge extension.** Add `limitHit` to `AgentActivityState` (rendered distinct
from `errored`). Wipe-on-restart semantics unchanged.

**Socket/CLI surface.** New namespaces, mirrored in the CLI:
- `account.list / add / remove / reorder / switch / token.get / usage.get`
- `decision.list / get / answer / dismiss`
Telemetry-style commands follow the off-main threading policy;
`account.token.get` is launch-time only. Focus policy: none of these commands
mutate focus.

**Persistence.** Registry file + queue state live outside the session
snapshot (`~/Library/Application Support/cmux/`). **No
`SessionSnapshotSchema` changes** → the #2306/#2308 migration hazard class is
structurally avoided.

## 4. Subscription switcher

### 4.1 Account registry & tokens
- `registry.json` (Application Support `cmux/claude-accounts/`): `[{name,
  order, addedAt, dry: {session?: until, week?: until, model?: {opus: until,
  …}}, invalid: Bool, lastUsage: {session%, week%, perModel%, fetchedAt}}]`.
  Active account = a one-line `active` pointer file beside it.
  **No tokens in the registry.**
- Tokens: one `0o600` file per account (`<name>.token`) in the same `0o700`
  directory, written atomically. **[AMENDED 2026-07-09]** The spec originally
  said Keychain; code exploration found cmux has zero Keychain-write code and
  deliberately migrated OFF Keychain to exactly this file pattern
  (`SocketControlPasswordStore`, `Sources/SocketControlSettings.swift:134,176`)
  — likely because per-tag debug bundle IDs would each trigger Keychain ACL
  prompts. Tokens follow the repo's established secret store instead.
- `cmux account add <name>`: hidden-input token prompt → live validation
  (usage fetch; fallback: minimal authenticated call) → store. `remove`
  deletes both halves. `switch` flips `activeAccount` for future launches only
  (running sessions are untouched).

### 4.2 Injection (wrapper change)
**[AMENDED 2026-07-09]** Before exec, the wrapper reads the `active` pointer
file and the named token file directly (two `head -n1` reads — no socket
round-trip, no timeout path, works even when the app socket is busy). The app
is the **sole writer** of those files (atomic); the wrapper only reads.
- Files present → `export CLAUDE_CODE_OAUTH_TOKEN`, plus
  `CMUX_CLAUDE_ACCOUNT=<name>` for attribution in hooks/registry. A
  pre-existing `CLAUDE_CODE_OAUTH_TOKEN` in the environment is respected and
  never overwritten.
- No accounts registered / files absent → no injection; behavior is
  byte-for-byte today's (keychain login). This is the compatibility guarantee.

Security note: token files are `0o600` in the user's own Application Support —
the same protection the app already uses for its socket-control password.

### 4.3 Usage poller
- Polls the endpoint Claude Code's `/usage` uses, per account, ~5 min cadence
  + immediately after any rotation + on `cmux account list`.
- **Implementation step 0 is verifying a setup-token can hit that endpoint.**
  It is unofficial. If unavailable: `lastUsage` stays unknown, selection
  degrades to registry order skipping dry/invalid accounts, and `account list`
  says so honestly.

### 4.4 Limit detection
- Screen watcher: every ~2 s, off-main, for panes whose agent state is
  `thinking` only, match the terminal snapshot against a **centralized pattern
  list** (limit banners, reset times, model-specific variants; same file also
  holds §5's dialog patterns). Never touches render/keystroke hot paths
  (`forceRefresh`, `hitTest` constraints in CLAUDE.md stand).
- Hook payloads (Stop/Notification) used opportunistically if they carry
  limit information — verify during implementation.

### 4.5 Rotation orchestrator
On limit-hit(pane, account, limitType, resetsAt?):
1. Mark account dry, scoped to the limit type, with reset time when parseable.
2. Select next account: non-dry, non-invalid **for the model in use**, max
   headroom (min of session/week headroom); tie → registry order.
3. Flip `activeAccount`.
4. Kill the pane's claude PID (SIGTERM) → wait for shell prompt → send
   `claude --resume <session-id>`. The wrapper re-runs and fetches the *new*
   token. Transcript is in the shared `~/.claude`, so the conversation
   resumes intact (prompt cache is lost; context is not).
5. On SessionStart confirmation, auto-send the nudge (`continue`,
   configurable).
6. Emit a non-blocking queue item + notification: "workspace X: rotated
   A → B (session limit, resets 3am)".

Other sessions on the dried account rotate **lazily** — the account-wide limit
will stop each of them on their next turn; the pointer is already flipped, so
each bounces once, cleanly.

**All accounts dry:** no rotation. Pane parks at the prompt, badge `limitHit`,
**blocking** queue item ("all accounts dry until ~3am"). When a reset time
passes or the poller sees headroom: un-dry, auto-resume parked panes that the
orchestrator parked, notify.

## 5. Decision queue

### 5.1 Item model
`DecisionItem {id, createdAt, workspace, pane, sessionId, project,
kind: permission | question | planApproval | needsInput | finished | error |
limitEvent, blocking: Bool, title, body, options: [{label, keySequence}],
freeTextAllowed: Bool, state: pending | answered(channel, at) | dismissed |
autoResolved}`

### 5.2 Capture (three sources, richest wins)
1. **Transcript tail.** On awaiting-input, read the JSONL tail.
   `AskUserQuestion` tool_use → structured question/options/descriptions.
   `ExitPlanMode` tool_use → plan body → planApproval item.
2. **Notification hook** (already wired): "needs permission" / "waiting for
   input" → creates/flags the blocking item with the payload message.
3. **Screen parse** (fallback; permission dialogs aren't in the transcript
   until answered): parse rendered option lines ("1. Yes / 2. Yes, don't ask
   again / 3. No") → key sequences. Parse failure → degraded item, still
   visible everywhere, answerable only at the Mac ("open at Mac").
- Stop hook → non-blocking `finished` item with a transcript-derived summary.

### 5.3 Answering & races
- Answer (any channel) → map to key sequence / typed text + enter → inject
  into the pane via existing send-key.
- **Guard:** answer applies only if (a) item is atomically still `pending` and
  (b) the prompt is still on screen. Loser of a race gets "already answered".
- Answering directly in the terminal auto-resolves the item everywhere — the
  existing UserPromptSubmit/PreToolUse hook signals (which already clear
  needs-input) drive `autoResolved`; Telegram messages edit in place, PWA
  updates via realtime.

### 5.4 Channels (contract: `publish/update/revoke` out, `onAnswer` in; core
fans out; first valid answer wins; channel failures independent, non-fatal)

**Overlay (local).** Floating overlay panel on the existing infra. Global
hotkey (default ⌘⇧D), inline answering, sidebar count badge. Always available
even if every remote channel is down. All user-facing strings localized
(`Localizable.xcstrings`, en + ja) per repo rule.

**Telegram.** Dedicated BYO bot (token in Keychain, entered in cmux settings).
The Mac app long-polls `getUpdates` outbound — **no server, no relay, works
behind NAT**. Blocking items → message + inline keyboard; free text →
force-reply; screenshots attach natively. Pairing: cmux displays a one-time
code, user sends it to the bot, chat id is bound; all other chats rejected.
Outcomes edit the original message ("✅ allowed · 14:32").

**PWA.** Next.js on Vercel + Ty's Supabase as relay: items table + realtime.
Mac upserts pending items and subscribes for answers. Pairing via QR code from
cmux → capability token (random namespace UUID) held by both sides; RLS scoped
to it. Web push for blocking items — with eyes open: iOS requires the
installed-PWA form and is flakier than Telegram. **Telegram is the reliable
buzzer; the PWA is the rich console** (plan bodies, diffs, comfortable
triage). Push policy: blocking-only (decision #10).

## 6. Failure handling

| Failure | Behavior |
|---|---|
| Token revoked/invalid | Distinct `invalid` flag (not dry): rotate past it, non-blocking alert to re-add token |
| Resume fails (corrupt transcript, `--resume` error) | One retry → blocking item + `errored` badge |
| Usage endpoint unavailable | Degrade selection to order-skipping-dry; show usage unknown |
| Telegram / relay outage | Channel-local failure, logged; overlay unaffected |
| All accounts dry | Park + blocking item + auto-resume on recovery (§4.5) |
| Screen-parse miss | Degraded "open at Mac" item, never silently dropped |
| Mac display sleep | cmux holds a power assertion while any live agent PID exists (open-lid fleet doesn't nap) |

## 7. Verification plan (repo policy: no local test runs)

- **CI unit:** selection-policy table tests (usage × dry × model → pick);
  pattern matchers against captured fixture text (limit banners + permission
  dialogs); DecisionItem lifecycle incl. double-answer race; registry CRUD
  with Keychain mocked.
- **tests_v2 (CI/VM):** `account.*` / `decision.*` socket round-trips.
- **Live (manual):** DEBUG-menu `simulate-limit` command fakes banner
  detection to exercise the full rotation path (kill → token swap → resume →
  nudge) without burning quota; one opportunistic real-limit validation when a
  limit naturally occurs. Phone e2e: answer a permission prompt from Telegram
  and from the PWA; verify injection + in-place edit + cross-channel resolve.
- Regression-test commit policy applies where a bug fix emerges (failing test
  first, fix second).

## 8. Out of scope (v1)

Auto-approve rules engine; digest notifications; per-workspace account
pinning; hosted/productized relay (v1 relay is Ty's Supabase; product story
later); non-Claude agents (Codex etc.); manual mid-session account switch for
a *running* session; local auth proxy (evaluated and rejected: resident
token-holding MITM, fragile against client updates).

## 9. Build order (each phase shippable)

1. **Foundation** — session registry, badge case, socket namespaces.
2. **Switcher** — registry/Keychain + CLI → wrapper injection → usage poller
   (incl. endpoint verification) → detection → rotation orchestrator.
3. **Queue core + overlay** — item model, capture pipeline, answering guard,
   floating panel.
4. **Telegram channel** — bot client, pairing, inline answering.
5. **PWA channel** — Supabase schema/RLS, Next.js app, pairing, web push.

## 10. Open items to verify during implementation

1. Usage endpoint reachable with a setup-token (gates usage-aware selection).
2. Exact SessionStart/Notification hook payload fields (session id, message
   text, limit info).
3. Key-sequence mapping for answering AskUserQuestion cards and permission
   dialogs across Claude Code versions (centralize patterns; expect drift).
4. `--resume <id>` behavior when the previous process died mid-tool-call.
5. iOS installed-PWA push reliability (informational — Telegram is the buzzer).
