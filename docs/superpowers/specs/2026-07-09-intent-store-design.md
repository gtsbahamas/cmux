# Intent Store — per-project intent as the spine of the portfolio operator

**Status:** Approved design (Ty, 2026-07-09). Brainstormed collaboratively; this is
the first slice of a larger vision. **Not yet implemented.**

**Scope of THIS spec:** ONE slice — the **Intent Store**. It defines *what a
project's intent is*, *where it lives*, *how it gets captured*, and *how it stays
current*. It deliberately does **not** build the gate, the channels, the executor,
the synopsis loop, or team comms — those are separate slices (see §12). The Intent
Store is the spine every one of those later reads.

---

## 1. The umbrella vision (context, not scope)

Ty runs a fleet of Claude Code agents across ~100 projects and is the bottleneck:
he switches between projects to answer questions, unblock stuck agents, feed next
tasks, and catch agents going off the rails. He wants to be mobile — golfing, off
the laptop — and still build/fix projects *by describing intent*, not by steering.

The target machine is a single loop:

```
request arrives (from Ty / a whitelisted person on a channel / a running agent)
   → resolve the project + load its INTENT
   → JUDGE against intent: does it fit? which authority tier?
        fits + within my authority → DO IT
        doesn't fit / above tier / low-intent → ESCALATE to Ty on whatever
                                                 channel he's on, with a proposed answer
   → EXECUTE (drive a Claude Code pane — proven capability — or dispatch to a dev)
   → confirm the requester → notify the team if something shipped
   → LOG the decision → SYNOPSIS Ty grades (good/bad call) → learn
```

Components hanging off that loop: **Intent Store** (this slice), the **Gate**, the
**Channels** (in/out, multi-modal), the **Executor**, **Synopsis + Grade**, **Team
Comms**, and **Fleet Awareness**. The template for the Gate/Channels/Executor already
exists in Ty's code — the **"Cue" WhatsApp intake** in `islandbiz-pro-next`
(`src/lib/cue/whatsapp/`): whitelisted person → LLM triage → safe stuff auto-fires →
one consequential action proposed → Ty approves via a Telegram card → guarded
executor runs it → requester confirmed → notified when shipped. Cue's action tiers
are `safe_auto` vs `approval_required`; the umbrella adds a third middle tier,
`intent_gated`, judged against this Intent Store.

**Why the Intent Store is first:** it is the spine every other box reads; it is the
safest slice (assembling + writing documentation, **zero autonomous action** on live
projects); and it is a hard prerequisite for the Gate. It also pays off immediately —
a real per-project intent doc that gets assembled makes every ordinary session sharper,
autonomy or not.

---

## 2. The intent model (A–J)

A project's intent is ten fields. The design principle: **the fields are exactly the
questions the agent would otherwise interrupt Ty with.** Capturing intent =
pre-answering future interruptions at a moment Ty has the context. A blank field is a
guaranteed future buzz on his phone.

| # | Field | What it is | Who supplies it | Read by |
|---|---|---|---|---|
| **A** | **Purpose** | What this project is, for whom, why it exists | Agent derives (CLAUDE.md/README), Ty confirms | Gate + Build |
| **B** | **Boundaries / anti-goals** | What it's explicitly *not*; what to never do here | **Ty authors** (agent proposes a draft from flaws/history) | Gate |
| **C** | **Current thrust** | What we're pushing *now*; what's frozen | Agent derives (recent commits/plan), Ty confirms | Gate |
| **D** | **Invariants** | Things that must never break (stack rules, schema-additive-only, compliance, money/customer safety) | Agent derives from code/CLAUDE.md; Ty adds business ones | Build |
| **E** | **Authority tiers** | What the agent may do alone vs. what always pings Ty | **Ty authors** (global default provided, §7) | Gate |
| **F** | **Who can ask + how to talk to them** | Whitelist, per-person trust, tone | Ty supplies people; agent derives tone | Gate |
| **G** | **Decided-against** | Dead ends, don't re-propose, and *why* | Agent derives from flaws/lessons; Ty adds | Build |
| **H** | **State & roadmap** | What's shipped, in flight, known issues | Live — from git + (future) Fleet Awareness | Build |
| **I** | **Open questions** | What *Ty* hasn't decided yet | **Ty authors** (agent proposes candidates) | Gate |
| **J** | **References** | Pointers to context not in code (a Drive doc, spec, Figma, dashboard, PDF) — stored as a pointer, dereferenced by the agent when it has access | Ty points; agent fetches & folds in | Gate + Build |

**The three irreducibly-Ty fields** (in no file, only he knows): **B, E, I**.
Everything else the agent assembles or dereferences. **J carries a behavior, not just
data:** when intent is thin or a request touches an area with no reference behind it,
the agent **proactively asks Ty for a doc** rather than guessing.

The gate mostly reads **A + B + C + E + F + I**; building mostly reads **D + G + H + I
+ J**. Same doc, two consumers.

---

## 3. Storage — hybrid (decided)

- **Per-repo file is the source of truth.** Each project carries its intent in-repo,
  versioned with the code, portable across machines, readable natively when the agent
  is working inside that repo.
- **A thin central index** enumerates every project → its intent-file path + a small
  set of cached gate-critical fields (E authority summary, F whitelist, stamps). The
  index is **derived from the files** (files win on conflict); it exists so the
  portfolio-wide Gate/Synopsis can enumerate all projects without walking every repo.

**Rationale:** this is a pattern Ty already runs — the `intent-queue` is a global
index over project-scoped capsules; `~/.claude/memory/projects/resources.json` is a
central map over per-repo configs. The Intent Store is the same shape.

**Locations (proposed; confirm at review):**
- Per-repo: `docs/intent.md` (versioned; sits beside `docs/superpowers/`).
- Central index: `~/.claude/intent/index.json`.
- A per-repo file may point the central index at itself via a one-line marker so the
  indexer can discover intent files by scanning known project roots.

---

## 4. File format + concrete skeleton

**Markdown, one `##` section per field A–J, with a small YAML frontmatter block for the
machine-critical bits the Gate must read *structured*** (E tiers, F whitelist, stamps).
Prose for the human-readable fields; the frontmatter is the machine contract.

Concrete skeleton (partially filled for `cmux` to show the shape):

```markdown
---
project: cmux
intent_version: 1
last_derived: 2026-07-09T00:00:00Z   # agent-refreshed fields
last_authored: 2026-07-09T00:00:00Z  # B/E/I, only Ty changes these
authority:
  default: inherit                    # inherits the global floor (§7)
  overrides:
    - action: push_to_remote
      tier: ask                       # tighten: never push without Ty
    - action: edit_docs
      tier: auto                      # loosen: docs edits are free
whitelist:
  - name: Ty
    trust: owner
references:
  - label: "Ghostty fork notes"
    pointer: "docs/ghostty-fork.md"
    access: local
---

## A. Purpose
Native macOS terminal (Ghostty-embedded) with workspaces, a built-in browser,
split panes, and a socket CLI for programmatic control.

## B. Boundaries / anti-goals   <!-- Ty-authored -->
- Do not add an app-level display link or manual draw loop (typing latency).
- Do not bump SessionSnapshotSchema.currentVersion (wipes users' layouts).
- ...

## C. Current thrust
Floating overlay panes; fleet/subscription tooling.

## D. Invariants
- Tagged builds only; never `open` an untagged cmux DEV.app.
- Off-main socket handlers for telemetry hot paths.
- Localize all user-facing strings (en + ja).

## E. Authority tiers   <!-- Ty-authored; structured copy in frontmatter -->
Inherit global floor. Override: never `git push` without Ty; docs edits are free.

## F. Who can ask + how to talk to them
Owner: Ty. Tone: direct, sassy, plain-language.

## G. Decided-against
- MediaRecorder.pause() for WebM seeking (broken) — use extractByPlayback.

## H. State & roadmap
Branch feat/floating-overlay-panes; fleet-switcher plan drafted.

## I. Open questions   <!-- Ty-authored -->
- Is the decision-queue a cmux feature or a server-side layer?

## J. References
- docs/ghostty-fork.md (local)
```

The frontmatter is the **machine contract** later slices bind to; the prose is for
humans and for the building agent's context.

---

## 5. Bootstrap flow (assemble + author)

For a given project, producing its `docs/intent.md` the first time:

1. **Assemble.** The agent reads everything derivable: the repo's code structure,
   `CLAUDE.md`/`README`, `git log`, the global flaws/lessons (`~/.claude/flaws`,
   `resources.json` lessons), the project's queued intent capsules, and **any doc Ty
   points at** (fetched if the agent has access — Drive, URL, file path).
2. **Draft ALL fields, including proposed B/E/I.** Ty does not fill blanks. The agent
   proposes anti-goals (mined from flaws/history/CLAUDE.md pitfalls), authority tiers
   (from the global default + what it observes), and open-questions (what looks
   genuinely undecided). Ty **corrects a draft**, which is far cheaper than authoring
   from scratch — and is exactly Ty's stated model ("you do the magic; when unsure,
   ask; I clarify").
3. **Review + author.** Ty corrects the three authored fields (and anything else).
4. **Commit + index.** On approval the file commits to the repo, and the central index
   is (re)built to include it.
5. **The "ask for docs" behavior** fires whenever a field comes out thin or a later
   request touches an area with no reference behind it: the agent prompts Ty for a doc
   rather than guessing, and folds in whatever he points to.

---

## 6. Staying current

- **Derivable fields (A, C, D, G, H)** auto-refresh cheaply — on session start inside
  that repo, and when a feature ships (updates H). `last_derived` stamps the refresh.
- **Authored fields (B, E, I)** are **never silently rewritten.** The agent only
  *proposes* an update when it notices drift (e.g., commits contradict a stated
  anti-goal). `last_authored` stamps Ty's last edit.
- The two stamps make staleness visible and keep the machine-critical frontmatter
  honest.

---

## 7. The authority default (E) — global floor + per-project override

A single safe floor every project inherits unless its intent says otherwise:

> **Never, without Ty: send a customer-facing message, deploy to production, move
> money, or read/write a customer's data.**

Each project's `E` can **tighten** (add more "ask" actions, e.g. cmux → never `git
push`) or **loosen** (mark specific actions "auto", e.g. docs edits). The floor is the
default; overrides are explicit and live in the frontmatter so the Gate reads them
structurally.

---

## 8. Implementation shape (decision — confirm at review)

The Intent Store is **language-agnostic and standalone**, not cmux-Swift and not tied
to any one consumer:

- Intent files are **Markdown**; the index is **JSON**; the reader is a small
  **CLI/library** (Python or TS, matching the `intent-queue` tooling style) living in
  Ty's `~/.claude` ecosystem.
- **Why decoupled:** the future consumers span runtimes — the Gate may live server-side
  (Cue is Next.js/Supabase), the Executor lives in cmux (Swift) and in Claude Code
  sessions. A language-agnostic files+index+reader layer serves all of them and
  forecloses nothing.
- cmux may later *surface* intent (a panel, a badge), but that is a later slice; this
  slice ships no Swift.

*(This is the one place I made an architectural call rather than asking. Flag it at
review if the Intent Store should instead be built into cmux directly.)*

---

## 9. Scope of THIS slice (what we build now)

**In:**
1. The `docs/intent.md` **schema** (frontmatter contract + A–J sections) as a
   documented template.
2. The central **index format** (`~/.claude/intent/index.json`) + a tool to (re)build
   it by discovering intent files.
3. A small **reader** (CLI/library) that loads a project's intent and exposes the
   machine-critical fields (E authority tiers, F whitelist) structurally, plus the full
   prose for an agent's context.
4. The **bootstrap procedure**, *proven* by producing real, Ty-approved
   `docs/intent.md` files for **three projects**: `cmux`, `islandbiz-pro-next`, and one
   customer-facing money/users app (`mobilego` or `islandlink` — chosen at bootstrap).

**Out (explicitly deferred to later slices):** the Gate reading intent to *decide*;
channels; the executor; the synopsis/grade loop; team comms; Fleet Awareness.

---

## 10. Interfaces later slices depend on

- **Gate** will call the reader for: A purpose, B anti-goals, C thrust, E authority
  tiers, F whitelist, I open-questions — to answer "does this request fit, and may I
  act alone?"
- **Synopsis** will read a decision ledger (future) keyed by project; intent supplies
  the "what should have happened" side.
- Therefore this slice must expose intent **machine-readably** (the YAML frontmatter +
  the reader), not only as prose.

---

## 11. Verification / acceptance

- **=[1]** Three real `docs/intent.md` files exist (`cmux`, `islandbiz-pro-next`, one
  customer-facing), each with all of A–J populated and the authored fields (B/E/I)
  explicitly reviewed and approved by Ty.
- **=[2]** The central index enumerates all three, derived from the files; deleting and
  rebuilding the index reproduces it (round-trip).
- **=[3]** The reader, given a project name, prints that project's E authority tiers and
  F whitelist as structured data (not just markdown text), and the full intent for agent
  context.
- **=[4]** The global authority floor is encoded once and demonstrably inherited by a
  project whose frontmatter says `default: inherit`, and overridden by one that tightens
  (`cmux` → `push_to_remote: ask`).

All acceptance is documentation/tooling — no autonomous action on any live project is
built or exercised in this slice.

---

## 12. Deferred slices (umbrella roadmap)

Each is its own spec → plan → build, in later sessions:

1. **Gate** — generalize Cue's action-tiering; add `intent_gated`; judge request-vs-intent.
2. **Channels** — multi-modal in/out (Telegram, SMS, iMessage, WhatsApp, email) to reach Ty anywhere.
3. **Executor** — drive a Claude Code pane (proven 2026-07-09 via `cmux send`/`send-key`) or dispatch to a dev.
4. **Synopsis + Grade** — the ledger of auto-decisions Ty grades; grades feed precision.
5. **Team Comms** — outbound to companies/teams about what shipped.
6. **Fleet Awareness** — the observe substrate (session registry + states) underneath it all.

---

## 13. Open questions (for this slice)

- Exact per-repo path: `docs/intent.md` vs. top-level `INTENT.md`.
- Exact central index location/name: `~/.claude/intent/index.json` vs. folding into an
  existing registry.
- Reader runtime: Python (matches several `~/.claude` tools) vs. TS.
- Which customer-facing app is the third bootstrap target: `mobilego` or `islandlink`.

---

## 14. Proven & grounded facts (2026-07-09, this session)

- **cmux can drive a live Claude Code TUI.** Verified: `cmux send --surface <s>
  "<text>\n"` submits into a pane; `cmux send-key <s> enter` submits staged text;
  drove a real `claude` (`v2.1.206`, Opus 4.8) — asked `48291+15736`, read back its
  reply `64027` in 6s. This is the Executor primitive for a later slice.
- **The Cue template is real** (`islandbiz-pro-next/src/lib/cue/whatsapp/`): Unipile
  WhatsApp intake → Anthropic classifier → `safe_auto` acks + Telegram
  `approval_required` card → guarded `executeAction` → dispatch to Feedback Hub →
  reporter confirmed → notified when shipped. **No billing in the intake half**
  (Ty's "and bills" recollection conflated it with Cue's data-monitoring *detectors*).
