---
project: cmux
intent_version: 1
last_derived: 2026-07-10T02:29:12Z
last_authored: 2026-07-10T02:29:12Z
authority:
  default: inherit          # inherit the global floor (send_customer_message, deploy_production, move_money, access_customer_data → ask)
  overrides:
    - action: push_to_remote
      tier: ask             # tighten: never push cmux without Ty
    - action: publish_release
      tier: ask             # tighten: cutting a release ships to all users via Sparkle
    - action: edit_docs
      tier: auto            # loosen: docs/markdown edits are free
whitelist:
  - name: Ty
    trust: owner
references:
  - label: "Operational brief (build/test/release, pitfalls, policies)"
    pointer: "CLAUDE.md"
    access: local
  - label: "Ghostty fork changes + conflict notes"
    pointer: "docs/ghostty-fork.md"
    access: local
  - label: "Autonomous fleet / portfolio-operator umbrella design"
    pointer: "docs/superpowers/specs/2026-07-09-autonomous-fleet-design.md"
    access: local
  - label: "Intent Store slice design (this system)"
    pointer: "docs/superpowers/specs/2026-07-09-intent-store-design.md"
    access: local
---

## A. Purpose
cmux is a native macOS terminal application (Swift/SwiftUI) that embeds the Ghostty
terminal engine via a forked submodule and adds what a plain terminal lacks: workspace
management, split panes, a built-in WKWebView browser, session persistence, and a
Unix-socket CLI (`cmux`) for programmatic control. For Ty, it is also the substrate
for running and supervising a fleet of Claude Code agents across many projects — the
socket lets an agent observe and drive other panes.

## B. Boundaries / anti-goals   <!-- Ty-authored -->
- **Typing latency is the product.** Do not add work to the latency-sensitive hot
  paths — `WindowTerminalHostView.hitTest()`, `TabItemView` (keep `.equatable()`),
  `TerminalSurface.forceRefresh()`. No app-level display link or manual
  `ghostty_surface_draw` loop.
- **Never wipe a user's layout.** Do not bump `SessionSnapshotSchema.currentVersion`;
  session-snapshot changes are additive-optional only.
- **Never build/launch untagged.** No bare `xcodebuild`, no `open` of an untagged
  `cmux DEV.app` — it collides with other agents' sockets/bundle IDs and steals focus.
- **Submodule safety.** Never commit a submodule change on a detached HEAD or without
  first pushing it to the fork's `main`; the pointer commit would orphan.
- **Socket commands must not steal macOS focus** (except the explicit focus-intent
  commands) and must stay off-main for telemetry hot paths.
- **No un-localized user-facing strings** (en + ja via `String(localized:)`).
- **No fake tests** — no source-text/AST/plist-existence assertions; test observable
  runtime behavior only.

## C. Current thrust
Floating overlay panes (`feat/floating-overlay-panes`), and the autonomous
portfolio-operator vision — of which the **Intent Store** (this file's own system) is
the first slice, being built on `feat/intent-store`. A fleet-switcher (subscription
auto-rotation) plan is drafted but deliberately paused in favor of the operator work.

## D. Invariants
- Tagged builds only: `./scripts/reload.sh --tag <slug>`; verify via a tagged
  `-derivedDataPath`. GhosttyKit/cmuxd rebuilt with Release/ReleaseFast.
- Off-main socket handlers for `report_*`/telemetry; main-actor only for commands that
  manipulate AppKit/Ghostty UI state.
- Terminal find overlay (`SurfaceSearchOverlay`) mounts from `GhosttySurfaceScrollView`
  (AppKit portal), not from SwiftUI panel containers.
- Custom drag-and-drop UTTypes declared in `Resources/Info.plist`.
- Tests run in CI / on the VM, never locally (except `cmux-unit` compile checks); python
  socket tests target a tagged socket only.

## E. Authority tiers   <!-- Ty-authored; structured copy in frontmatter -->
Inherit the global floor. cmux has no customers or money, so the floor rarely bites —
but **cutting a release ships to all users via Sparkle**, so `publish_release` stays
`ask`. `push_to_remote` is also `ask` (don't push cmux without Ty). Docs/markdown edits
are `auto`. Everything else — code, tests, tagged builds, local experiments — is `auto`.

## F. Who can ask + how to talk to them
Owner: **Ty** (only requester). Tone: direct, sassy, plain-language; lead with the
answer; no corporate hedging. Other Claude Code agents run *inside* cmux but are
supervised subjects, not requesters against cmux itself.

## G. Decided-against
- `MediaRecorder.pause()` for WebM seeking — produces broken seeking; use the
  `extractByPlayback` fallback.
- App-level display link / manual per-frame draw loop — caused typing lag; rejected in
  favor of Ghostty's own wakeups/renderer.
- Committing submodule changes on a detached HEAD — orphans the commit; always branch +
  push to the fork first.
- Source-text / metadata-existence regression tests — banned as fake; verify runtime
  behavior or the built bundle instead.

## H. State & roadmap
On `feat/intent-store` (branched from `feat/floating-overlay-panes`). Shipped recently:
floating overlay panes, `cmux float` subcommands, `cmux icat` (Kitty inline images).
In flight: the Intent Store tool (`~/.claude/intent/`, Tasks 1–5 done, 24 tests green)
+ this cmux intent file. Drafted-but-paused: the fleet-switcher subscription-rotation
plan. Ghostty fork tracked against upstream in the `ghostty/` submodule.
- 2026-07-10: Gate-slice design approved —
  `docs/superpowers/specs/2026-07-10-gate-slice-design.md`.

## I. Open questions   <!-- Ty-authored -->
- Does the portfolio-operator's decision-queue / gate live **inside cmux** (Swift) or as
  a **server-side layer** (Cue is Next.js/Supabase)? Raised in the autonomous-fleet spec,
  still open.
- Does the fleet-switcher (subscription auto-rotation) still get built, and does it merge
  into the portfolio-operator, or ship standalone?
- Which customer-facing app is the third Intent Store bootstrap target — `mobilego` or
  `islandlink`?

## J. References
- `CLAUDE.md` — the operational brief (build/test/release commands, pitfalls, policies).
- `docs/ghostty-fork.md` — fork changes and conflict notes.
- `docs/superpowers/specs/2026-07-09-autonomous-fleet-design.md` — the umbrella design.
- `docs/superpowers/specs/2026-07-09-intent-store-design.md` — this slice's design.
