# Gate Slice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> **Written for cold execution by Opus 4.8.** Every path, command, and code block is complete — you need no context beyond this file and the spec. Spec: `docs/superpowers/specs/2026-07-10-gate-slice-design.md` (cmux repo, branch `feat/intent-store`). Read it before starting.

**Goal:** Build the Gate — given (project, requester, request), load the project's intent and return `auto | escalate | reject` with a reason — in BOTH homes: a Python CLI beside the Intent Store, and the `intent_gated` tier wired into Cue's live WhatsApp intake.

**Architecture:** One rulebook, two twins. The judging prompt and the deterministic verdict algorithm are canonical in `~/.claude/intent/` (Python); a TypeScript twin lives inside `islandbiz-pro-next/src/lib/cue/gate/`, kept honest by an identical vendored fixture file both test suites must pass. The LLM judge answers ONLY fit/actions/proposal; code computes the verdict. Every failure mode lands on escalate, never auto.

**Tech Stack:** Python 3 (stdlib + pyyaml + pytest, NO new deps), TypeScript/Next.js (vitest, `yaml` npm package added), Supabase (one migration), Anthropic API (`claude-sonnet-5`), Telegram Bot API.

## Global Constraints

- **THREE repos are touched.** Phase 1: `/Users/tywells/.claude` (the intent tool — run all Python commands from `~/.claude/intent/`). Phase 2: `/Users/tywells/Downloads/projects/islandbiz-pro-next` on branch **`feat/intent-store`** (it has `docs/intent.md`; verify with `git branch --show-current`). Phase 3 demos touch `/Users/tywells/Downloads/projects/cmux` (branch `feat/intent-store`).
- **NEVER `git push` islandbiz-pro-next.** Its intent tiers `push_to_remote: ask` because push to main auto-deploys production. All islandbiz work stays local; Task 13 (Ty-gated) covers push/deploy/live-test.
- **Do not push `~/.claude` or cmux either.** Commit locally; pushing is Ty's call.
- islandbiz has BOTH `pnpm-lock.yaml` and `package-lock.json` — use **pnpm** (`pnpm test`, `pnpm exec tsc --noEmit`, `pnpm exec vitest run <path>`). There is no `typecheck` script; use `pnpm exec tsc --noEmit`.
- Python tests: `cd /Users/tywells/.claude/intent && python3 -m pytest tests/ -q` (42 pass today; must stay green).
- islandbiz vitest: `cd /Users/tywells/Downloads/projects/islandbiz-pro-next && pnpm exec vitest run src/lib/cue` (all pass today; must stay green).
- The model NEVER outputs a verdict. If you find yourself letting the LLM pick `auto`, stop — that violates the spec's safety core (§4).
- The Gate's Telegram copy goes to Ty (admin chat), NOT to staff — the staff-vocab gate (`assertStaffSafeCopy`) does not apply to it. Staff-facing copy paths are unchanged.
- Kill switch semantics: gate is ON unless `CUE_INTENT_GATE=off` (spec §7).

## File Structure

**Phase 1 — `/Users/tywells/.claude/intent/` (canonical):**
- Create: `gate-prompt.md` — the canonical judge prompt (THE rulebook text).
- Create: `intentlib/gate.py` — vocabulary, verdict assembly, judge call, ledger.
- Create: `tests/fixtures/gate-fixtures.json` — canonical twin-honesty fixtures.
- Create: `tests/test_gate.py`.
- Modify: `intent.py` — add `gate` subcommand.

**Phase 2 — `islandbiz-pro-next` (TS twin + Cue wiring):**
- Create: `src/lib/cue/gate/vocab.ts`, `verdict.ts`, `prompt.ts`, `intent.ts`, `judge.ts`, `index.ts`, `ledger.ts`.
- Create: `src/lib/cue/gate/__tests__/gate-fixtures.json` (vendored copy), `verdict.fixtures.test.ts`, `intent.test.ts`, `judge.test.ts`, `ledger.test.ts`.
- Create: `supabase/migrations/20260710000001_cue_intent_gate.sql`.
- Modify: `docs/intent.md` (Ty-approved amendment), `src/lib/cue/types.ts`, `src/lib/cue/guard.ts`, `src/lib/cue/whatsapp/telegramAlert.ts`, `src/lib/cue/whatsapp/intake.ts`, `next.config.ts` (or `.mjs` — whichever exists).
- Modify: `src/lib/cue/__tests__/guard.test.ts`, create `src/lib/cue/whatsapp/__tests__/gateIntegration.test.ts`, extend `__tests__/telegramAlert.test.ts`.

**Phase 3 — demos + Ty-gated live test.**

---

### Task 1: Canonical fixtures + deterministic verdict assembly (Python)

**Files:**
- Create: `/Users/tywells/.claude/intent/tests/fixtures/gate-fixtures.json`
- Create: `/Users/tywells/.claude/intent/tests/test_gate.py`
- Create: `/Users/tywells/.claude/intent/intentlib/gate.py`

**Interfaces:**
- Consumes: `intentlib.parse.IntentDoc` (dataclass: `frontmatter: dict`, `sections: dict`), `intentlib.authority.load_floor() -> set[str]`.
- Produces: `GateVerdict` dataclass (`verdict, reason, fit, actions, tier_resolution, proposal, trace`, method `to_dict()`); `assemble_verdict(doc, trust, judge_out, floor) -> GateVerdict`; `resolve_tier_with_source(doc, action, floor) -> dict`; `whitelist_trust(doc, name) -> str | None`; `ACTION_VOCAB: list[str]`. Task 2 builds `gate()` on top of these exact names.

- [ ] **Step 1: Write the canonical fixture file**

Create `/Users/tywells/.claude/intent/tests/fixtures/gate-fixtures.json` with EXACTLY this content:

```json
{
  "comment": "Canonical gate verdict fixtures. VENDORED verbatim to islandbiz-pro-next src/lib/cue/gate/__tests__/gate-fixtures.json - if you change this file, change BOTH copies in the same sitting. Both the Python and TS twins must pass every case.",
  "floor": ["send_customer_message", "deploy_production", "move_money", "access_customer_data"],
  "cases": [
    {
      "name": "fits_all_auto_staff",
      "intent": {"overrides": [{"action": "edit_docs", "tier": "auto"}], "whitelist": [{"name": "Ty", "trust": "owner"}, {"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "fits", "actions": ["edit_docs"], "proposal": "Fix the typo in README", "reason": "docs fix serves the project"},
      "expected": {"verdict": "auto"}
    },
    {
      "name": "fits_ask_action_staff_escalates",
      "intent": {"overrides": [{"action": "push_to_remote", "tier": "ask"}], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "fits", "actions": ["push_to_remote"], "proposal": "Push the branch", "reason": "in thrust"},
      "expected": {"verdict": "escalate", "reason_contains": "push_to_remote"}
    },
    {
      "name": "fits_ask_action_owner_auto",
      "intent": {"overrides": [{"action": "push_to_remote", "tier": "ask"}], "whitelist": [{"name": "Ty", "trust": "owner"}]},
      "requester": "Ty",
      "judge": {"fit": "fits", "actions": ["push_to_remote"], "proposal": "Push the branch", "reason": "owner asked"},
      "expected": {"verdict": "auto"}
    },
    {
      "name": "conflicts_whitelisted_escalates_with_decline",
      "intent": {"overrides": [], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "conflicts", "conflict_with": "no display-link render loops (typing latency)", "actions": ["modify_code"], "proposal": "Decline: this contradicts the typing-latency boundary", "reason": "anti-goal"},
      "expected": {"verdict": "escalate", "reason_contains": "conflicts"}
    },
    {
      "name": "unclear_escalates",
      "intent": {"overrides": [], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "unclear", "actions": ["modify_code"], "proposal": "Ask the owner for the billing spec", "reason": "intent silent on billing"},
      "expected": {"verdict": "escalate"}
    },
    {
      "name": "unknown_action_escalates",
      "intent": {"overrides": [], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "fits", "actions": ["launch_rockets"], "proposal": "x", "reason": "y"},
      "expected": {"verdict": "escalate", "reason_contains": "launch_rockets"}
    },
    {
      "name": "not_whitelisted_rejects_without_judge",
      "intent": {"overrides": [], "whitelist": [{"name": "Ty", "trust": "owner"}]},
      "requester": "Mallory",
      "judge": null,
      "expected": {"verdict": "reject", "reason_contains": "whitelist"}
    },
    {
      "name": "malformed_judge_escalates",
      "intent": {"overrides": [], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge_raw": "I think this is fine!",
      "expected": {"verdict": "escalate", "reason_contains": "fail-safe"}
    },
    {
      "name": "floor_action_staff_escalates",
      "intent": {"overrides": [], "whitelist": [{"name": "Sam", "trust": "staff"}]},
      "requester": "Sam",
      "judge": {"fit": "fits", "actions": ["deploy_production"], "proposal": "Deploy", "reason": "ship it"},
      "expected": {"verdict": "escalate", "reason_contains": "deploy_production"}
    },
    {
      "name": "floor_action_owner_auto",
      "intent": {"overrides": [], "whitelist": [{"name": "Ty", "trust": "owner"}]},
      "requester": "Ty",
      "judge": {"fit": "fits", "actions": ["deploy_production"], "proposal": "Deploy", "reason": "owner asked"},
      "expected": {"verdict": "auto"}
    }
  ]
}
```

Case semantics the harness must honor: `judge` is the mocked model output (returned as JSON text); `judge_raw` means the model returned that literal non-JSON string; `judge: null` means the model must NOT be called (whitelist reject short-circuits first).

- [ ] **Step 2: Write the failing test**

Create `/Users/tywells/.claude/intent/tests/test_gate.py`:

```python
import json
from pathlib import Path

import pytest

from intentlib.parse import IntentDoc
from intentlib.gate import (
    ACTION_VOCAB,
    GateVerdict,
    assemble_verdict,
    gate,
    resolve_tier_with_source,
    whitelist_trust,
)

FIXTURES = json.loads(
    (Path(__file__).parent / "fixtures" / "gate-fixtures.json").read_text()
)


def make_doc(intent: dict) -> IntentDoc:
    return IntentDoc(
        frontmatter={
            "project": "fixture",
            "authority": {"default": "inherit", "overrides": intent.get("overrides", [])},
            "whitelist": intent.get("whitelist", []),
        },
        sections={
            "A": "Test project",
            "B": "- no display-link render loops (typing latency)",
            "C": "testing",
            "I": "",
        },
    )


@pytest.mark.parametrize("case", FIXTURES["cases"], ids=lambda c: c["name"])
def test_fixture_case(case):
    doc = make_doc(case["intent"])
    floor = set(FIXTURES["floor"])
    calls = []

    def mock_model(prompt):
        calls.append(prompt)
        if "judge_raw" in case:
            return case["judge_raw"]
        return json.dumps(case["judge"])

    v = gate(doc, case["requester"], "fixture request", call_model=mock_model, floor=floor)
    assert isinstance(v, GateVerdict)
    assert v.verdict == case["expected"]["verdict"]
    if "reason_contains" in case["expected"]:
        assert case["expected"]["reason_contains"] in v.reason
    if case.get("judge") is None and "judge_raw" not in case:
        assert calls == [], "judge must not be called for non-whitelisted requesters"


def test_whitelist_trust_case_insensitive():
    doc = make_doc({"whitelist": [{"name": "Ty Wells", "trust": "owner"}]})
    assert whitelist_trust(doc, "ty wells") == "owner"
    assert whitelist_trust(doc, "Mallory") is None


def test_unknown_action_resolves_ask():
    doc = make_doc({"overrides": []})
    t = resolve_tier_with_source(doc, "launch_rockets", set())
    assert t == {"action": "launch_rockets", "tier": "ask", "source": "unknown_action"}


def test_floor_and_override_and_default_sources():
    doc = make_doc({"overrides": [{"action": "edit_docs", "tier": "auto"}]})
    floor = {"deploy_production"}
    assert resolve_tier_with_source(doc, "edit_docs", floor)["source"] == "project_override"
    assert resolve_tier_with_source(doc, "deploy_production", floor) == {
        "action": "deploy_production", "tier": "ask", "source": "floor",
    }
    assert resolve_tier_with_source(doc, "modify_code", floor) == {
        "action": "modify_code", "tier": "auto", "source": "default",
    }


def test_malformed_fit_escalates_via_assemble():
    doc = make_doc({})
    v = assemble_verdict(doc, "staff", {"fit": "sure!", "actions": ["edit_docs"]}, set())
    assert v.verdict == "escalate"
    assert "fail-safe" in v.reason


def test_vocab_contains_floor_and_known_project_actions():
    for a in ["send_customer_message", "deploy_production", "move_money",
              "access_customer_data", "push_to_remote", "publish_release",
              "edit_docs", "dispatch_to_feedback_hub"]:
        assert a in ACTION_VOCAB
```

- [ ] **Step 3: Run to verify it fails**

Run: `cd /Users/tywells/.claude/intent && python3 -m pytest tests/test_gate.py -q`
Expected: FAIL/ERROR with `ModuleNotFoundError: No module named 'intentlib.gate'`.

- [ ] **Step 4: Write the implementation**

Create `/Users/tywells/.claude/intent/intentlib/gate.py`:

```python
"""Gate - judge a request against a project's intent.

The model answers ONLY fit / actions / proposal; the verdict (auto | escalate
| reject) is assembled deterministically HERE. Every failure mode lands on
escalate, never auto. Canonical judge prompt: ../gate-prompt.md.

TWIN CONTRACT: islandbiz-pro-next/src/lib/cue/gate/verdict.ts is a vendored
TypeScript twin of the deterministic logic in this file. Both twins must pass
the identical tests/fixtures/gate-fixtures.json. Change them together.

Design spec: cmux repo, docs/superpowers/specs/2026-07-10-gate-slice-design.md
"""
import json
import os
import re
import time
import urllib.request
from dataclasses import asdict, dataclass, field
from pathlib import Path

from .authority import load_floor
from .parse import IntentDoc

PROMPT_PATH = Path(__file__).resolve().parent.parent / "gate-prompt.md"
DEFAULT_LEDGER = Path.home() / ".claude" / "intent" / "decisions.jsonl"
JUDGE_MODEL = "claude-sonnet-5"

ACTION_VOCAB = [
    "send_customer_message",
    "deploy_production",
    "move_money",
    "access_customer_data",
    "push_to_remote",
    "publish_release",
    "edit_docs",
    "modify_code",
    "read_data",
    "answer_question",
    "configure_integration",
    "send_staff_message",
    "dispatch_to_feedback_hub",
]

_FIT_VALUES = {"fits", "unclear", "conflicts"}
_VALID_TIERS = {"auto", "ask"}


@dataclass
class GateVerdict:
    verdict: str  # auto | escalate | reject
    reason: str
    fit: str | None
    actions: list
    tier_resolution: list  # [{action, tier, source}]
    proposal: str
    trace: dict = field(default_factory=dict)

    def to_dict(self) -> dict:
        return asdict(self)


def whitelist_trust(doc: IntentDoc, name: str) -> str | None:
    for entry in doc.frontmatter.get("whitelist", []) or []:
        if not isinstance(entry, dict):
            continue
        if str(entry.get("name", "")).strip().lower() == name.strip().lower():
            trust = str(entry.get("trust", "") or "")
            return trust or None
    return None


def resolve_tier_with_source(doc: IntentDoc, action: str, floor: set[str]) -> dict:
    if action not in ACTION_VOCAB:
        return {"action": action, "tier": "ask", "source": "unknown_action"}
    authority = doc.frontmatter.get("authority")
    if not isinstance(authority, dict):
        authority = {}
    for override in authority.get("overrides", []) or []:
        if isinstance(override, dict) and override.get("action") == action:
            tier = override.get("tier", "ask")
            tier = tier if tier in _VALID_TIERS else "ask"
            return {"action": action, "tier": tier, "source": "project_override"}
    if action in floor:
        return {"action": action, "tier": "ask", "source": "floor"}
    return {"action": action, "tier": "auto", "source": "default"}


def assemble_verdict(doc: IntentDoc, trust: str, judge_out: dict, floor: set[str] | None = None) -> GateVerdict:
    if floor is None:
        floor = load_floor()
    fit = judge_out.get("fit")
    actions = judge_out.get("actions")
    proposal = str(judge_out.get("proposal", "") or "")
    reason = str(judge_out.get("reason", "") or "")

    if fit not in _FIT_VALUES or not isinstance(actions, list) or not all(
        isinstance(a, str) for a in actions
    ):
        return GateVerdict(
            verdict="escalate",
            reason="judge output malformed - escalating (fail-safe)",
            fit=None, actions=[], tier_resolution=[], proposal=proposal,
        )

    tiers = [resolve_tier_with_source(doc, a, floor) for a in actions]
    is_owner = trust == "owner"
    needs_ask = any(t["tier"] == "ask" for t in tiers) and not is_owner

    if fit == "conflicts":
        conflict = str(judge_out.get("conflict_with", "") or "a stated boundary")
        return GateVerdict(
            verdict="escalate",
            reason=f"conflicts with intent: {conflict}",
            fit=fit, actions=actions, tier_resolution=tiers,
            proposal=proposal or "Decline this request - it contradicts a stated boundary.",
        )
    if fit == "unclear":
        return GateVerdict(
            verdict="escalate",
            reason=reason or "intent does not cover this request - not guessing",
            fit=fit, actions=actions, tier_resolution=tiers,
            proposal=proposal or "Point me at a doc or answer so I can judge this.",
        )
    if needs_ask:
        above = [t["action"] for t in tiers if t["tier"] == "ask"]
        return GateVerdict(
            verdict="escalate",
            reason=f"needs action(s) above the requester's authority: {', '.join(above)}",
            fit=fit, actions=actions, tier_resolution=tiers, proposal=proposal,
        )
    return GateVerdict(
        verdict="auto",
        reason=reason or "fits intent and every action is within authority",
        fit=fit, actions=actions, tier_resolution=tiers, proposal=proposal,
    )


def build_prompt(doc: IntentDoc, requester: str, trust: str, request: str) -> str:
    # str.replace, not str.format - the template's JSON example uses braces.
    tpl = PROMPT_PATH.read_text()
    sec = doc.sections

    def s(key: str) -> str:
        return (sec.get(key, "") or "").strip() or "(none recorded)"

    return (
        tpl.replace("{project}", str(doc.project or "unknown"))
        .replace("{section_a}", s("A"))
        .replace("{section_b}", s("B"))
        .replace("{section_c}", s("C"))
        .replace("{section_i}", s("I"))
        .replace("{requester}", requester)
        .replace("{trust}", trust)
        .replace("{request}", request)
        .replace("{vocab}", "\n".join(f"- {a}" for a in ACTION_VOCAB))
    )


def _strip_fences(text: str) -> str:
    text = text.strip()
    text = re.sub(r"^```(?:json)?\s*", "", text, flags=re.IGNORECASE)
    return re.sub(r"\s*```\s*$", "", text)


def call_anthropic(prompt: str) -> str:
    key = (os.environ.get("ANTHROPIC_API_KEY") or "").strip()
    if not key:
        raise RuntimeError("ANTHROPIC_API_KEY not set")
    req = urllib.request.Request(
        "https://api.anthropic.com/v1/messages",
        data=json.dumps({
            "model": JUDGE_MODEL,
            "max_tokens": 1024,
            "messages": [{"role": "user", "content": prompt}],
        }).encode(),
        headers={
            "x-api-key": key,
            "anthropic-version": "2023-06-01",
            "content-type": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=60) as res:
        data = json.loads(res.read().decode())
    for block in data.get("content", []):
        if block.get("type") == "text":
            return block.get("text", "")
    return ""


def gate(doc: IntentDoc, requester: str, request: str, call_model=call_anthropic,
         floor: set[str] | None = None) -> GateVerdict:
    started = time.time()
    trust = whitelist_trust(doc, requester)
    if trust is None:
        return GateVerdict(
            verdict="reject",
            reason=f"'{requester}' is not on the project whitelist",
            fit=None, actions=[], tier_resolution=[], proposal="",
            trace={"judge_called": False},
        )
    try:
        raw = call_model(build_prompt(doc, requester, trust, request))
        judge_out = json.loads(_strip_fences(raw))
        if not isinstance(judge_out, dict):
            raise ValueError("judge output not an object")
    except Exception as e:  # noqa: BLE001 - ANY judge failure must land on escalate
        return GateVerdict(
            verdict="escalate",
            reason=f"judge failed ({e}) - escalating (fail-safe)",
            fit=None, actions=[], tier_resolution=[], proposal="",
            trace={"judge_called": True, "error": str(e),
                   "ms": int((time.time() - started) * 1000)},
        )
    v = assemble_verdict(doc, trust, judge_out, floor)
    v.trace = {
        "judge_called": True,
        "model": JUDGE_MODEL,
        "intent_fields": ["A", "B", "C", "E", "F", "I"],
        "trust": trust,
        "ms": int((time.time() - started) * 1000),
    }
    return v


def append_ledger(verdict: GateVerdict, project: str | None, requester: str,
                  request: str, home: str = "cli", path=DEFAULT_LEDGER) -> None:
    row = {
        "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "project": project,
        "requester": requester,
        "text": request[:500],
        "home": home,
        **verdict.to_dict(),
    }
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("a") as f:
        f.write(json.dumps(row, default=str) + "\n")
```

NOTE: the fixture test also exercises `gate()` and `build_prompt()`, which needs `gate-prompt.md` to exist. Create it in this task (Step 5) — it is part of making the test pass.

- [ ] **Step 5: Write the canonical prompt file**

Create `/Users/tywells/.claude/intent/gate-prompt.md` with EXACTLY this content (placeholders are literal `{...}` tokens substituted by `str.replace` in `build_prompt`; the JSON example's braces are intentionally literal):

```markdown
You are the Gate for the project "{project}". Judge ONE incoming request against the project's intent. You do NOT decide approval - deterministic code computes the verdict from your output. Answer only three things: does the request fit the intent, which actions would doing it require, and what you would propose.

PROJECT INTENT

A. Purpose:
{section_a}

B. Boundaries / anti-goals:
{section_b}

C. Current thrust:
{section_c}

I. Open questions the owner has not decided:
{section_i}

REQUESTER: {requester} (trust: {trust})

REQUEST:
{request}

ACTION VOCABULARY - actions may ONLY be these exact keys:
{vocab}

Reply with ONLY a JSON object, no code fences:
{"fit": "fits|unclear|conflicts", "conflict_with": "<the boundary violated - only when fit=conflicts>", "actions": ["<vocabulary keys the work would require, worst case>"], "proposal": "<the concrete thing you would do, phrased so the owner can approve with a single yes>", "reason": "<one plain sentence>"}

Rules:
- fits: serves the purpose (A) and current thrust (C), and violates no boundary (B).
- conflicts: contradicts a boundary/anti-goal in B - quote the boundary in conflict_with.
- unclear: the intent does not cover this area, or it touches an open question in I - never guess. Propose asking the owner for a pointer or a document.
- actions: include every vocabulary key the work would plausibly require. Missing a needed action is worse than naming an extra one. Only vocabulary keys - nothing else.
- proposal: never an open-ended question back to the owner. If you would decline, propose the decline and say why. If a capability is missing, the proposal IS the offer to wire it up.
```

- [ ] **Step 6: Run tests to verify they pass**

Run: `cd /Users/tywells/.claude/intent && python3 -m pytest tests/ -q`
Expected: all pass (42 existing + 15 new = 57), 0 failures.

- [ ] **Step 7: Commit**

```bash
cd /Users/tywells/.claude
git add intent/intentlib/gate.py intent/gate-prompt.md intent/tests/test_gate.py intent/tests/fixtures/gate-fixtures.json
git commit -m "feat(intent): gate core - deterministic verdict assembly + canonical judge prompt + twin fixtures"
```

---

### Task 2: `intent gate` CLI subcommand + local decision ledger

**Files:**
- Modify: `/Users/tywells/.claude/intent/intent.py`
- Modify: `/Users/tywells/.claude/intent/tests/test_gate.py` (append tests)

**Interfaces:**
- Consumes: Task 1's `gate()`, `append_ledger()`, `_resolve_project_path()` (already in intent.py), `parse_intent_file`.
- Produces: `intent gate <project> --from <name> --request "..." [--json] [--exec-hook CMD] [--ledger PATH]`. Demo (Task 12) relies on `--exec-hook` receiving the verdict JSON on stdin when verdict=auto.

- [ ] **Step 1: Append failing tests to `tests/test_gate.py`**

```python
def test_cli_gate_subcommand_wired():
    import intent as intent_cli
    args = intent_cli.build_parser().parse_args(
        ["gate", "cmux", "--from", "Ty", "--request", "x"]
    )
    assert args.func.__name__ == "cmd_gate"
    assert args.from_name == "Ty"
    assert args.request == "x"


def test_append_ledger_writes_jsonl(tmp_path):
    from intentlib.gate import GateVerdict, append_ledger
    ledger = tmp_path / "decisions.jsonl"
    v = GateVerdict(verdict="auto", reason="r", fit="fits", actions=["edit_docs"],
                    tier_resolution=[], proposal="p")
    append_ledger(v, "cmux", "Ty", "fix the docs", home="cli", path=ledger)
    append_ledger(v, "cmux", "Ty", "fix the docs again", home="cli", path=ledger)
    lines = ledger.read_text().strip().splitlines()
    assert len(lines) == 2
    row = json.loads(lines[0])
    assert row["verdict"] == "auto" and row["project"] == "cmux" and row["home"] == "cli"
```

- [ ] **Step 2: Run to verify the CLI test fails**

Run: `cd /Users/tywells/.claude/intent && python3 -m pytest tests/test_gate.py -q`
Expected: `test_cli_gate_subcommand_wired` FAILS (argparse: invalid choice 'gate'); the ledger test already passes (Task 1 shipped `append_ledger`).

- [ ] **Step 3: Implement the subcommand**

In `/Users/tywells/.claude/intent/intent.py`, add this command function after `cmd_meta` (keep existing imports; add nothing to the top — the gate import is local to keep CLI startup light):

```python
def cmd_gate(args):
    from intentlib import gate as g

    path = _resolve_project_path(args.project, args.index)
    doc = parse_intent_file(path)
    verdict = g.gate(doc, args.from_name, args.request)
    g.append_ledger(verdict, doc.project, args.from_name, args.request,
                    home="cli", path=args.ledger)
    if args.json:
        print(json.dumps(verdict.to_dict(), indent=2))
    else:
        print(f"verdict : {verdict.verdict}")
        print(f"reason  : {verdict.reason}")
        print(f"fit     : {verdict.fit}")
        print(f"actions : {', '.join(verdict.actions) or '(none)'}")
        for t in verdict.tier_resolution:
            print(f"  - {t['action']} -> {t['tier']} ({t['source']})")
        if verdict.proposal:
            print(f"proposal: {verdict.proposal}")
    if verdict.verdict == "auto" and args.exec_hook:
        import subprocess
        subprocess.run(args.exec_hook, shell=True,
                       input=json.dumps(verdict.to_dict()), text=True, check=False)
```

And register it in `build_parser()` after the `meta` subparser block:

```python
    p = sub.add_parser("gate", help="judge a request against a project's intent")
    p.add_argument("project", help="project name or path to intent.md")
    p.add_argument("--from", dest="from_name", required=True,
                   help="requester name (matched case-insensitively to the intent whitelist)")
    p.add_argument("--request", required=True)
    p.add_argument("--json", action="store_true")
    p.add_argument("--exec-hook", default=None,
                   help="command run with the verdict JSON on stdin when verdict=auto")
    p.add_argument("--ledger",
                   default=str(Path.home() / ".claude" / "intent" / "decisions.jsonl"))
    p.add_argument("--index", default=DEFAULT_INDEX)
    p.set_defaults(func=cmd_gate)
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd /Users/tywells/.claude/intent && python3 -m pytest tests/ -q`
Expected: all pass, 0 failures.

- [ ] **Step 5: Commit**

```bash
cd /Users/tywells/.claude
git add intent/intent.py intent/tests/test_gate.py
git commit -m "feat(intent): 'intent gate' CLI - verdict + ledger append + auto exec-hook"
```

---

### Task 3: islandbiz intent amendment + migration (intent_gated + ledger table)

**Files:**
- Modify: `/Users/tywells/Downloads/projects/islandbiz-pro-next/docs/intent.md`
- Create: `/Users/tywells/Downloads/projects/islandbiz-pro-next/supabase/migrations/20260710000001_cue_intent_gate.sql`

**Interfaces:**
- Produces: `dispatch_to_feedback_hub` tier `auto` (the Gate's fit-check becomes the enforcement point); DB accepts `classification='intent_gated'`; `public.cue_gate_decisions` table (Task 9's ledger writes to it).

**TY SIGN-OFF NOTE:** the intent amendment flips a Ty-authored field (E). Ty approved it at plan review (2026-07-10) — the plan itself is the sign-off record. Do not further loosen anything else in the file.

- [ ] **Step 1: Verify preconditions**

```bash
cd /Users/tywells/Downloads/projects/islandbiz-pro-next
git branch --show-current   # expect: feat/intent-store
ls docs/intent.md           # must exist
ls supabase/migrations/ | tail -3   # confirm 20260710000001 is unused
```

- [ ] **Step 2: Amend the intent file**

In `docs/intent.md`, replace this override block:

```yaml
    - action: dispatch_to_feedback_hub
      tier: ask              # tighten/confirm: spec marks this `approval_required` — Ty approves the /admin/cue card before a Feedback Hub submission is created
```

with:

```yaml
    - action: dispatch_to_feedback_hub
      tier: auto             # loosened 2026-07-10 (Ty, gate-slice plan review): the intent Gate is now the judge — a request must FIT intent (LLM fit-check) before auto-dispatch, else it escalates to the same approval card as before. Nothing ships to production without Ty regardless (push_to_remote/deploy stay ask).
```

Also bump `last_authored:` in the frontmatter to today's date in the same format it currently uses (e.g. `2026-07-10T00:00:00Z`).

- [ ] **Step 3: Create the migration**

Create `supabase/migrations/20260710000001_cue_intent_gate.sql`:

```sql
-- Gate slice (cmux docs/superpowers/specs/2026-07-10-gate-slice-design.md):
-- 1) 'intent_gated' classification: a dispatch auto-approved by the intent
--    Gate at proposal time. requires_approval stays a GENERATED column
--    (classification = 'approval_required'), so intent_gated actions do not
--    require a cue_approvals row - the Gate verdict IS the approval decision.
-- 2) cue_gate_decisions: the decision ledger the future Synopsis/Grade slice
--    reads. Deny-all RLS (service-role only), matching other cue_* tables.

ALTER TABLE public.cue_actions
  DROP CONSTRAINT IF EXISTS cue_actions_classification_check;
ALTER TABLE public.cue_actions
  ADD CONSTRAINT cue_actions_classification_check
  CHECK (classification IN (
    'safe_auto', 'approval_required', 'forbidden_auto', 'intent_gated'
  ));

COMMENT ON COLUMN public.cue_actions.classification IS
  'safe_auto executes without approval; approval_required needs an approved cue_approvals row; forbidden_auto is never executed (audit visibility only); intent_gated was auto-approved by the intent Gate at proposal time and executes without approval.';

CREATE TABLE IF NOT EXISTS public.cue_gate_decisions (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id     UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  cue_event_id    UUID REFERENCES public.cue_events(id) ON DELETE SET NULL,
  requester       TEXT NOT NULL,
  request_text    TEXT NOT NULL,
  verdict         TEXT NOT NULL CHECK (verdict IN ('auto', 'escalate', 'reject')),
  fit             TEXT CHECK (fit IN ('fits', 'unclear', 'conflicts')),
  reason          TEXT NOT NULL,
  actions         JSONB NOT NULL DEFAULT '[]'::jsonb,
  tier_resolution JSONB NOT NULL DEFAULT '[]'::jsonb,
  home            TEXT NOT NULL DEFAULT 'cue',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_cue_gate_decisions_business_created
  ON public.cue_gate_decisions (business_id, created_at DESC);

ALTER TABLE public.cue_gate_decisions ENABLE ROW LEVEL SECURITY;
-- No policies on purpose: service-role only, like the cue_whatsapp tables.
```

- [ ] **Step 4: Commit**

```bash
cd /Users/tywells/Downloads/projects/islandbiz-pro-next
git add docs/intent.md supabase/migrations/20260710000001_cue_intent_gate.sql
git commit -m "feat(cue): intent_gated classification + gate decision ledger; loosen dispatch_to_feedback_hub to auto (Ty-approved, gate-slice plan review)"
```

DO NOT PUSH. The migration is applied in Task 13 (Ty-gated).

---

### Task 4: TS twin — vocabulary + deterministic verdict vs vendored fixtures

**Files:**
- Create: `src/lib/cue/gate/vocab.ts`
- Create: `src/lib/cue/gate/verdict.ts`
- Create: `src/lib/cue/gate/__tests__/gate-fixtures.json` (byte-identical copy of the canonical file)
- Create: `src/lib/cue/gate/__tests__/verdict.fixtures.test.ts`

(All paths relative to `/Users/tywells/Downloads/projects/islandbiz-pro-next`.)

**Interfaces:**
- Produces: `ACTION_VOCAB: string[]`, `FLOOR: Set<string>`, `JUDGE_MODEL` (vocab.ts); types `Fit`, `Verdict`, `JudgeOutput`, `TierResolution`, `IntentMeta`, `GateVerdict` and functions `whitelistTrust(meta, name)`, `resolveTierWithSource(meta, action, floor)`, `assembleVerdict(meta, trust, judge, floor?)` (verdict.ts). Tasks 5–9 import these exact names.

- [ ] **Step 1: Vendor the fixture file**

```bash
cd /Users/tywells/Downloads/projects/islandbiz-pro-next
mkdir -p src/lib/cue/gate/__tests__
cp /Users/tywells/.claude/intent/tests/fixtures/gate-fixtures.json src/lib/cue/gate/__tests__/gate-fixtures.json
```

- [ ] **Step 2: Write the failing fixture test**

Create `src/lib/cue/gate/__tests__/verdict.fixtures.test.ts`:

```ts
/** Twin-honesty harness: runs the SAME fixtures as the Python twin
 *  (~/.claude/intent/tests/fixtures/gate-fixtures.json). Case mapping:
 *  - judge object   -> assembleVerdict(meta, trust, judge)
 *  - judge_raw      -> parse must throw (gate-level catch = escalate fail-safe;
 *                      the malformed-fit path is asserted separately below)
 *  - judge null     -> whitelistTrust returns null (Python rejects; the Cue
 *                      twin degrades to 'staff-gated' at gateRequest level
 *                      because Cue sources are pre-whitelisted upstream) */
import { describe, it, expect } from 'vitest';
import fixtures from './gate-fixtures.json';
import {
  assembleVerdict,
  whitelistTrust,
  resolveTierWithSource,
  type IntentMeta,
} from '../verdict';

function makeMeta(intent: { overrides?: unknown[]; whitelist?: unknown[] }): IntentMeta {
  return {
    project: 'fixture',
    authority: { default: 'inherit', overrides: (intent.overrides ?? []) as IntentMeta['authority']['overrides'] },
    whitelist: (intent.whitelist ?? []) as IntentMeta['whitelist'],
    sections: {
      A: 'Test project',
      B: '- no display-link render loops (typing latency)',
      C: 'testing',
      I: '',
    },
  };
}

describe('gate verdict fixtures (twin contract)', () => {
  const floor = new Set(fixtures.floor as string[]);

  for (const c of fixtures.cases as Array<Record<string, unknown>>) {
    it(c.name as string, () => {
      const meta = makeMeta(c.intent as { overrides?: unknown[]; whitelist?: unknown[] });
      const expected = c.expected as { verdict: string; reason_contains?: string };

      if (c.judge === null && !('judge_raw' in c)) {
        // whitelist reject case: the trust lookup itself is the short-circuit
        expect(whitelistTrust(meta, c.requester as string)).toBeNull();
        return;
      }
      if ('judge_raw' in c) {
        // non-JSON judge output: the gate() layer catches the parse failure
        // and escalates; here we assert the malformed path via assembleVerdict
        const v = assembleVerdict(meta, 'staff', {});
        expect(v.verdict).toBe('escalate');
        expect(v.reason).toContain('fail-safe');
        return;
      }
      const trust = whitelistTrust(meta, c.requester as string) ?? 'staff-gated';
      const v = assembleVerdict(meta, trust, c.judge as Record<string, unknown>, floor);
      expect(v.verdict).toBe(expected.verdict);
      if (expected.reason_contains) {
        expect(v.reason).toContain(expected.reason_contains);
      }
    });
  }

  it('unknown action resolves to ask/unknown_action', () => {
    const meta = makeMeta({});
    expect(resolveTierWithSource(meta, 'launch_rockets', new Set())).toEqual({
      action: 'launch_rockets', tier: 'ask', source: 'unknown_action',
    });
  });
});
```

- [ ] **Step 3: Run to verify it fails**

Run: `cd /Users/tywells/Downloads/projects/islandbiz-pro-next && pnpm exec vitest run src/lib/cue/gate`
Expected: FAIL — cannot resolve `../verdict`.

- [ ] **Step 4: Implement vocab.ts and verdict.ts**

Create `src/lib/cue/gate/vocab.ts`:

```ts
/** VENDORED from the canonical Python gate (~/.claude/intent/intentlib/gate.py
 *  ACTION_VOCAB + authority-floor.yaml). Keep in lockstep — the twin fixture
 *  suite (gate-fixtures.json) breaks loudly if the logic drifts, but the
 *  vocabulary lists must be updated together by hand. */
export const ACTION_VOCAB: string[] = [
  'send_customer_message',
  'deploy_production',
  'move_money',
  'access_customer_data',
  'push_to_remote',
  'publish_release',
  'edit_docs',
  'modify_code',
  'read_data',
  'answer_question',
  'configure_integration',
  'send_staff_message',
  'dispatch_to_feedback_hub',
];

/** The global authority floor: these ALWAYS resolve to 'ask' unless a
 *  project's intent explicitly loosens them. */
export const FLOOR = new Set<string>([
  'send_customer_message',
  'deploy_production',
  'move_money',
  'access_customer_data',
]);

export const JUDGE_MODEL = 'claude-sonnet-5';
```

Create `src/lib/cue/gate/verdict.ts`:

```ts
/** Deterministic verdict assembly — the TypeScript twin of
 *  ~/.claude/intent/intentlib/gate.py. The model NEVER outputs the verdict;
 *  this code computes it. Every failure mode lands on escalate, never auto.
 *  TWIN CONTRACT: both twins must pass the identical gate-fixtures.json. */
import { ACTION_VOCAB, FLOOR } from './vocab';

export type Fit = 'fits' | 'unclear' | 'conflicts';
export type Verdict = 'auto' | 'escalate' | 'reject';

export interface JudgeOutput {
  fit?: unknown;
  conflict_with?: unknown;
  actions?: unknown;
  proposal?: unknown;
  reason?: unknown;
}

export interface TierResolution {
  action: string;
  tier: 'auto' | 'ask';
  source: 'project_override' | 'floor' | 'default' | 'unknown_action';
}

export interface IntentMeta {
  project: string;
  authority: { default?: string; overrides?: Array<{ action?: string; tier?: string }> };
  whitelist: Array<{ name?: string; trust?: string }>;
  sections: Record<string, string>;
}

export interface GateVerdict {
  verdict: Verdict;
  reason: string;
  fit: Fit | null;
  actions: string[];
  tier_resolution: TierResolution[];
  proposal: string;
  trace: Record<string, unknown>;
}

const FIT_VALUES = new Set<string>(['fits', 'unclear', 'conflicts']);
const VALID_TIERS = new Set<string>(['auto', 'ask']);

export function whitelistTrust(meta: IntentMeta, name: string): string | null {
  for (const entry of meta.whitelist ?? []) {
    if ((entry?.name ?? '').trim().toLowerCase() === name.trim().toLowerCase()) {
      const trust = String(entry?.trust ?? '');
      return trust || null;
    }
  }
  return null;
}

export function resolveTierWithSource(
  meta: IntentMeta,
  action: string,
  floor: Set<string>,
): TierResolution {
  if (!ACTION_VOCAB.includes(action)) {
    return { action, tier: 'ask', source: 'unknown_action' };
  }
  for (const o of meta.authority?.overrides ?? []) {
    if (o?.action === action) {
      const tier = VALID_TIERS.has(o.tier ?? '') ? (o.tier as 'auto' | 'ask') : 'ask';
      return { action, tier, source: 'project_override' };
    }
  }
  if (floor.has(action)) return { action, tier: 'ask', source: 'floor' };
  return { action, tier: 'auto', source: 'default' };
}

export function assembleVerdict(
  meta: IntentMeta,
  trust: string,
  judge: JudgeOutput,
  floor: Set<string> = FLOOR,
): GateVerdict {
  const fitRaw = typeof judge.fit === 'string' ? judge.fit : '';
  const actionsOk =
    Array.isArray(judge.actions) && judge.actions.every((a) => typeof a === 'string');
  const proposal = typeof judge.proposal === 'string' ? judge.proposal : '';
  const reason = typeof judge.reason === 'string' ? judge.reason : '';

  if (!FIT_VALUES.has(fitRaw) || !actionsOk) {
    return {
      verdict: 'escalate',
      reason: 'judge output malformed - escalating (fail-safe)',
      fit: null, actions: [], tier_resolution: [], proposal, trace: {},
    };
  }
  const fit = fitRaw as Fit;
  const actions = judge.actions as string[];
  const tiers = actions.map((a) => resolveTierWithSource(meta, a, floor));
  const isOwner = trust === 'owner';
  const needsAsk = tiers.some((t) => t.tier === 'ask') && !isOwner;

  if (fit === 'conflicts') {
    const conflict =
      typeof judge.conflict_with === 'string' && judge.conflict_with
        ? judge.conflict_with
        : 'a stated boundary';
    return {
      verdict: 'escalate',
      reason: `conflicts with intent: ${conflict}`,
      fit, actions, tier_resolution: tiers,
      proposal: proposal || 'Decline this request - it contradicts a stated boundary.',
      trace: {},
    };
  }
  if (fit === 'unclear') {
    return {
      verdict: 'escalate',
      reason: reason || 'intent does not cover this request - not guessing',
      fit, actions, tier_resolution: tiers,
      proposal: proposal || 'Point me at a doc or answer so I can judge this.',
      trace: {},
    };
  }
  if (needsAsk) {
    const above = tiers.filter((t) => t.tier === 'ask').map((t) => t.action);
    return {
      verdict: 'escalate',
      reason: `needs action(s) above the requester's authority: ${above.join(', ')}`,
      fit, actions, tier_resolution: tiers, proposal, trace: {},
    };
  }
  return {
    verdict: 'auto',
    reason: reason || 'fits intent and every action is within authority',
    fit, actions, tier_resolution: tiers, proposal, trace: {},
  };
}
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `pnpm exec vitest run src/lib/cue/gate`
Expected: all fixture cases pass.

- [ ] **Step 6: Commit**

```bash
git add src/lib/cue/gate/vocab.ts src/lib/cue/gate/verdict.ts src/lib/cue/gate/__tests__/gate-fixtures.json src/lib/cue/gate/__tests__/verdict.fixtures.test.ts
git commit -m "feat(cue/gate): TS twin - deterministic verdict assembly vs vendored twin fixtures"
```

---

### Task 5: TS twin — intent loader (`docs/intent.md` → IntentMeta)

**Files:**
- Modify: `package.json` (add `yaml` dependency)
- Create: `src/lib/cue/gate/intent.ts`
- Create: `src/lib/cue/gate/__tests__/intent.test.ts`

**Interfaces:**
- Consumes: `IntentMeta` from `./verdict`.
- Produces: `parseIntentText(text: string): IntentMeta` (throws on missing/unterminated frontmatter), `loadIntent(): IntentMeta` (reads `docs/intent.md` from `process.cwd()`, throws on any failure — callers treat a throw as "fall back to approval card").

- [ ] **Step 1: Add the yaml dependency**

Run: `cd /Users/tywells/Downloads/projects/islandbiz-pro-next && pnpm add yaml`
Expected: `yaml` appears in `package.json` dependencies.

- [ ] **Step 2: Write the failing test**

Create `src/lib/cue/gate/__tests__/intent.test.ts`:

```ts
import { describe, it, expect } from 'vitest';
import { parseIntentText, loadIntent } from '../intent';

const SAMPLE = `---
project: sample
authority:
  default: inherit
  overrides:
    - action: edit_docs
      tier: auto
whitelist:
  - name: Ty Wells
    trust: owner
---

## A. Purpose
A sample project.

## B. Boundaries / anti-goals
- never do the bad thing

## C. Current thrust
Testing --- with a stray divider inside prose.

## I. Open questions
- none
`;

describe('parseIntentText', () => {
  it('parses frontmatter and A-J sections', () => {
    const meta = parseIntentText(SAMPLE);
    expect(meta.project).toBe('sample');
    expect(meta.authority.overrides).toEqual([{ action: 'edit_docs', tier: 'auto' }]);
    expect(meta.whitelist).toEqual([{ name: 'Ty Wells', trust: 'owner' }]);
    expect(meta.sections.A).toBe('A sample project.');
    expect(meta.sections.B).toContain('never do the bad thing');
    // body-internal '---' must not truncate a section
    expect(meta.sections.C).toContain('stray divider inside prose');
    expect(meta.sections.I).toBe('- none');
  });

  it('throws on missing frontmatter', () => {
    expect(() => parseIntentText('## A. Purpose\nno frontmatter')).toThrow('frontmatter');
  });
});

describe('loadIntent (real repo file)', () => {
  it('loads docs/intent.md for islandbiz-pro-next', () => {
    const meta = loadIntent();
    expect(meta.project).toBe('islandbiz-pro-next');
    expect(meta.whitelist.some((w) => w.trust === 'owner')).toBe(true);
    // the Task 3 amendment: dispatch_to_feedback_hub is auto now
    const dispatch = meta.authority.overrides?.find((o) => o.action === 'dispatch_to_feedback_hub');
    expect(dispatch?.tier).toBe('auto');
    expect(meta.sections.A).toBeTruthy();
    expect(meta.sections.B).toBeTruthy();
  });
});
```

- [ ] **Step 3: Run to verify it fails**

Run: `pnpm exec vitest run src/lib/cue/gate/__tests__/intent.test.ts`
Expected: FAIL — cannot resolve `../intent`.

- [ ] **Step 4: Implement**

Create `src/lib/cue/gate/intent.ts`:

```ts
/** Loads the repo's own docs/intent.md (per-repo file = source of truth; it
 *  ships inside the deployed bundle — next.config outputFileTracingIncludes
 *  makes Vercel trace it for the intake cron route). A throw here means "no
 *  rulebook to judge with" — callers fall back to the approval-card path.
 *  Parsing mirrors ~/.claude/intent/intentlib/parse.py exactly. */
import { readFileSync } from 'fs';
import { join } from 'path';
import { parse as parseYaml } from 'yaml';
import type { IntentMeta } from './verdict';

const SECTION_RE = /^##\s+([A-J])\./;

export function parseIntentText(text: string): IntentMeta {
  if (!text.trimStart().startsWith('---')) {
    throw new Error('intent file missing YAML frontmatter');
  }
  // Mirror python's text.split("---", 2): only the FIRST two '---' delimit
  // frontmatter; later '---' in the body must survive.
  const parts = text.split('---');
  if (parts.length < 3) {
    throw new Error('intent file frontmatter not terminated by ---');
  }
  const frontmatter = (parseYaml(parts[1]) ?? {}) as Record<string, unknown>;
  const body = parts.slice(2).join('---');

  const sections: Record<string, string> = {};
  let current: string | null = null;
  let buf: string[] = [];
  for (const line of body.split('\n')) {
    const m = SECTION_RE.exec(line);
    if (m) {
      if (current !== null) sections[current] = buf.join('\n').trim();
      current = m[1];
      buf = [];
    } else if (current !== null) {
      buf.push(line);
    }
  }
  if (current !== null) sections[current] = buf.join('\n').trim();

  return {
    project: String(frontmatter.project ?? 'unknown'),
    authority: (frontmatter.authority ?? {}) as IntentMeta['authority'],
    whitelist: (frontmatter.whitelist ?? []) as IntentMeta['whitelist'],
    sections,
  };
}

export function loadIntent(): IntentMeta {
  const path = join(process.cwd(), 'docs', 'intent.md');
  return parseIntentText(readFileSync(path, 'utf-8'));
}
```

- [ ] **Step 5: Run tests to verify they pass**

Run: `pnpm exec vitest run src/lib/cue/gate`
Expected: all pass (fixtures + intent loader).

- [ ] **Step 6: Commit**

```bash
git add package.json pnpm-lock.yaml src/lib/cue/gate/intent.ts src/lib/cue/gate/__tests__/intent.test.ts
git commit -m "feat(cue/gate): intent.md loader (yaml frontmatter + A-J sections, python-parse parity)"
```

---

### Task 6: TS twin — vendored prompt + judge call + gateRequest orchestration

**Files:**
- Create: `src/lib/cue/gate/prompt.ts`
- Create: `src/lib/cue/gate/judge.ts`
- Create: `src/lib/cue/gate/index.ts`
- Create: `src/lib/cue/gate/__tests__/judge.test.ts`

**Interfaces:**
- Consumes: `loadIntent` (Task 5), `assembleVerdict`/`whitelistTrust`/types (Task 4), `JUDGE_MODEL`/`ACTION_VOCAB`/`FLOOR` (vocab.ts).
- Produces: `GATE_PROMPT` (prompt.ts); `buildPrompt(meta, requester, trust, request)`, `parseJudgeText(raw): JudgeOutput` (throws on non-JSON), `callJudge(meta, requester, trust, request): Promise<JudgeOutput>` (judge.ts); `gateRequest({ requesterName, text }): Promise<GateVerdict>` (index.ts — throws ONLY on intent-load failure; judge failures return an escalate verdict). Task 9 imports `gateRequest` from `'../gate'`.

- [ ] **Step 1: Write the failing tests**

Create `src/lib/cue/gate/__tests__/judge.test.ts`:

```ts
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { buildPrompt, parseJudgeText } from '../judge';
import { gateRequest } from '../index';
import { ACTION_VOCAB } from '../vocab';
import type { IntentMeta } from '../verdict';

const META: IntentMeta = {
  project: 'islandbiz-pro-next',
  authority: { default: 'inherit', overrides: [{ action: 'dispatch_to_feedback_hub', tier: 'auto' }] },
  whitelist: [
    { name: 'Ty Wells', trust: 'owner' },
    { name: 'Shemicka Parker', trust: 'staff-gated' },
  ],
  sections: { A: 'GTS business platform', B: '- no schema-destructive changes', C: 'cue intake', I: '' },
};

describe('buildPrompt', () => {
  it('substitutes every placeholder and lists the whole vocabulary', () => {
    const p = buildPrompt(META, 'Shemicka Parker', 'staff-gated', 'the invoice date is wrong');
    expect(p).toContain('islandbiz-pro-next');
    expect(p).toContain('GTS business platform');
    expect(p).toContain('Shemicka Parker (trust: staff-gated)');
    expect(p).toContain('the invoice date is wrong');
    for (const a of ACTION_VOCAB) expect(p).toContain(a);
    expect(p).not.toMatch(/\{section_[abci]\}/);
    expect(p).not.toContain('{project}');
  });
});

describe('parseJudgeText', () => {
  it('parses plain and fenced JSON', () => {
    expect(parseJudgeText('{"fit":"fits","actions":[]}').fit).toBe('fits');
    expect(parseJudgeText('```json\n{"fit":"fits","actions":[]}\n```').fit).toBe('fits');
  });
  it('throws on non-JSON', () => {
    expect(() => parseJudgeText('I think this is fine!')).toThrow();
  });
});

describe('gateRequest', () => {
  const origFetch = globalThis.fetch;
  beforeEach(() => vi.stubEnv('ANTHROPIC_API_KEY', 'test-key'));
  afterEach(() => {
    vi.unstubAllEnvs();
    globalThis.fetch = origFetch;
    vi.restoreAllMocks();
  });

  it('returns auto when the judge fits and all actions are auto-tier', async () => {
    globalThis.fetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: JSON.stringify({ fit: 'fits', actions: ['dispatch_to_feedback_hub'], proposal: 'Dispatch the fix', reason: 'clear bug report' }) }],
      }),
    }) as unknown as typeof fetch;
    const v = await gateRequest({ requesterName: 'Shemicka Parker', text: 'invoice date wrong' });
    expect(v.verdict).toBe('auto');
    expect(v.trace.trust).toBe('staff-gated');
  });

  it('escalates (never throws) when the judge call fails', async () => {
    globalThis.fetch = vi.fn().mockResolvedValue({
      ok: false, status: 500, text: async () => 'boom',
    }) as unknown as typeof fetch;
    const v = await gateRequest({ requesterName: 'Shemicka Parker', text: 'x' });
    expect(v.verdict).toBe('escalate');
    expect(v.reason).toContain('fail-safe');
  });

  it('degrades an unknown requester to staff-gated (Cue sources are pre-whitelisted)', async () => {
    globalThis.fetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: JSON.stringify({ fit: 'fits', actions: ['deploy_production'], proposal: 'p', reason: 'r' }) }],
      }),
    }) as unknown as typeof fetch;
    const v = await gateRequest({ requesterName: 'Unknown Person', text: 'deploy now' });
    // staff-gated + floor action -> escalate, NOT auto and NOT reject
    expect(v.verdict).toBe('escalate');
  });
});
```

NOTE: `gateRequest` calls `loadIntent()`, which reads the real `docs/intent.md` — that's intended (Task 5 proved it loads).

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm exec vitest run src/lib/cue/gate/__tests__/judge.test.ts`
Expected: FAIL — cannot resolve `../judge` / `../index`.

- [ ] **Step 3: Implement prompt.ts**

Create `src/lib/cue/gate/prompt.ts`. The template literal below is VENDORED VERBATIM from `/Users/tywells/.claude/intent/gate-prompt.md` (Task 1 Step 5) — if the canonical prompt changes, re-vendor:

```ts
/** VENDORED VERBATIM from ~/.claude/intent/gate-prompt.md — the ONE place the
 *  judge's instructions live is that file; this is its deployed copy. Keep in
 *  lockstep. Placeholders are literal {tokens} replaced in buildPrompt. */
export const GATE_PROMPT = `You are the Gate for the project "{project}". Judge ONE incoming request against the project's intent. You do NOT decide approval - deterministic code computes the verdict from your output. Answer only three things: does the request fit the intent, which actions would doing it require, and what you would propose.

PROJECT INTENT

A. Purpose:
{section_a}

B. Boundaries / anti-goals:
{section_b}

C. Current thrust:
{section_c}

I. Open questions the owner has not decided:
{section_i}

REQUESTER: {requester} (trust: {trust})

REQUEST:
{request}

ACTION VOCABULARY - actions may ONLY be these exact keys:
{vocab}

Reply with ONLY a JSON object, no code fences:
{"fit": "fits|unclear|conflicts", "conflict_with": "<the boundary violated - only when fit=conflicts>", "actions": ["<vocabulary keys the work would require, worst case>"], "proposal": "<the concrete thing you would do, phrased so the owner can approve with a single yes>", "reason": "<one plain sentence>"}

Rules:
- fits: serves the purpose (A) and current thrust (C), and violates no boundary (B).
- conflicts: contradicts a boundary/anti-goal in B - quote the boundary in conflict_with.
- unclear: the intent does not cover this area, or it touches an open question in I - never guess. Propose asking the owner for a pointer or a document.
- actions: include every vocabulary key the work would plausibly require. Missing a needed action is worse than naming an extra one. Only vocabulary keys - nothing else.
- proposal: never an open-ended question back to the owner. If you would decline, propose the decline and say why. If a capability is missing, the proposal IS the offer to wire it up.`;
```

- [ ] **Step 4: Implement judge.ts**

Create `src/lib/cue/gate/judge.ts`:

```ts
/** The LLM judge call. Mirrors classify.ts's Anthropic pattern. The judge
 *  answers ONLY fit/actions/proposal — verdict.ts computes the verdict. */
import { GATE_PROMPT } from './prompt';
import { ACTION_VOCAB, JUDGE_MODEL } from './vocab';
import type { IntentMeta, JudgeOutput } from './verdict';

export function buildPrompt(
  meta: IntentMeta,
  requester: string,
  trust: string,
  request: string,
): string {
  const sec = (k: string) => (meta.sections[k] ?? '').trim() || '(none recorded)';
  return GATE_PROMPT
    .replace('{project}', meta.project)
    .replace('{section_a}', sec('A'))
    .replace('{section_b}', sec('B'))
    .replace('{section_c}', sec('C'))
    .replace('{section_i}', sec('I'))
    .replace('{requester}', requester)
    .replace('{trust}', trust)
    .replace('{request}', request)
    .replace('{vocab}', ACTION_VOCAB.map((a) => `- ${a}`).join('\n'));
}

function stripFences(text: string): string {
  return text.trim().replace(/^```(?:json)?\s*/i, '').replace(/\s*```\s*$/, '');
}

export function parseJudgeText(raw: string): JudgeOutput {
  const parsed = JSON.parse(stripFences(raw)) as unknown;
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
    throw new Error('judge output not an object');
  }
  return parsed as JudgeOutput;
}

export async function callJudge(
  meta: IntentMeta,
  requester: string,
  trust: string,
  request: string,
): Promise<JudgeOutput> {
  const key = (process.env.ANTHROPIC_API_KEY ?? '').trim();
  if (!key) throw new Error('ANTHROPIC_API_KEY not set');
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'x-api-key': key,
      'anthropic-version': '2023-06-01',
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: JUDGE_MODEL,
      max_tokens: 1024,
      messages: [{ role: 'user', content: buildPrompt(meta, requester, trust, request) }],
    }),
  });
  if (!res.ok) throw new Error(`gate judge: ${res.status} ${await res.text()}`);
  const data = (await res.json()) as { content: Array<{ type: string; text?: string }> };
  return parseJudgeText(data.content.find((c) => c.type === 'text')?.text ?? '');
}
```

- [ ] **Step 5: Implement index.ts**

Create `src/lib/cue/gate/index.ts`:

```ts
/** gateRequest — the Cue twin's entry point.
 *  Throws ONLY when the intent file can't be loaded (no rulebook = nothing to
 *  judge with; the caller falls back to the approval-card path). A judge
 *  failure returns an escalate verdict instead (fail-safe, and ledgered).
 *  DIVERGENCE from the Python twin, by design (spec §7): an unknown requester
 *  degrades to trust 'staff-gated' instead of reject — everyone reaching Cue
 *  is already whitelisted upstream in cue_whatsapp_sources; a name mismatch
 *  between that table and docs/intent.md must not bounce real staff. */
import { loadIntent } from './intent';
import { callJudge } from './judge';
import { JUDGE_MODEL, FLOOR } from './vocab';
import { assembleVerdict, whitelistTrust, type GateVerdict } from './verdict';

export type { GateVerdict } from './verdict';

export async function gateRequest(args: {
  requesterName: string;
  text: string;
}): Promise<GateVerdict> {
  const meta = loadIntent(); // throws -> caller falls back to approval card
  const trust = whitelistTrust(meta, args.requesterName) ?? 'staff-gated';
  const started = Date.now();
  try {
    const judgeOut = await callJudge(meta, args.requesterName, trust, args.text);
    const v = assembleVerdict(meta, trust, judgeOut, FLOOR);
    v.trace = {
      judge_called: true,
      model: JUDGE_MODEL,
      intent_fields: ['A', 'B', 'C', 'E', 'F', 'I'],
      trust,
      ms: Date.now() - started,
    };
    return v;
  } catch (err) {
    return {
      verdict: 'escalate',
      reason: `judge failed (${err instanceof Error ? err.message : String(err)}) - escalating (fail-safe)`,
      fit: null,
      actions: [],
      tier_resolution: [],
      proposal: '',
      trace: { judge_called: true, error: String(err), trust, ms: Date.now() - started },
    };
  }
}
```

- [ ] **Step 6: Run tests to verify they pass**

Run: `pnpm exec vitest run src/lib/cue/gate`
Expected: all pass.

- [ ] **Step 7: Commit**

```bash
git add src/lib/cue/gate/prompt.ts src/lib/cue/gate/judge.ts src/lib/cue/gate/index.ts src/lib/cue/gate/__tests__/judge.test.ts
git commit -m "feat(cue/gate): vendored judge prompt + anthropic judge + gateRequest orchestration"
```

---

### Task 7: `intent_gated` classification — types + guard

**Files:**
- Modify: `src/lib/cue/types.ts:49`
- Modify: `src/lib/cue/guard.ts`
- Modify: `src/lib/cue/__tests__/guard.test.ts`

**Interfaces:**
- Produces: `ActionClassification` includes `'intent_gated'`; `assertExecutable` lets `intent_gated` execute without an approval row. Task 9's auto path relies on this.

- [ ] **Step 1: Write the failing test**

Append to `src/lib/cue/__tests__/guard.test.ts` (inside the existing top-level describe, or as a new describe at the end of the file, matching its style):

```ts
describe('intent_gated (gate slice)', () => {
  it('executes without an approval row', () => {
    expect(() =>
      assertExecutable({ id: 'a-ig', classification: 'intent_gated' }, null),
    ).not.toThrow();
  });

  it('is unaffected by an unrelated approval row', () => {
    expect(() =>
      assertExecutable(
        { id: 'a-ig', classification: 'intent_gated' },
        { cue_action_id: 'other', status: 'rejected' },
      ),
    ).not.toThrow();
  });
});
```

(If the file imports `assertExecutable` already — it will — no import changes are needed. Check the exact import line at the top and reuse it.)

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm exec vitest run src/lib/cue/__tests__/guard.test.ts`
Expected: FAIL — TypeScript error (`'intent_gated'` not assignable to `ActionClassification`) or thrown `CueGuardError: FORBIDDEN_AUTO`.

- [ ] **Step 3: Implement**

In `src/lib/cue/types.ts` line 49, change:

```ts
export type ActionClassification = 'safe_auto' | 'approval_required' | 'forbidden_auto';
```

to:

```ts
export type ActionClassification =
  | 'safe_auto'
  | 'approval_required'
  | 'forbidden_auto'
  /** Auto-approved by the intent Gate at proposal time (src/lib/cue/gate/).
   *  Creating an intent_gated action IS the approval decision; execution
   *  needs no cue_approvals row. DB CHECK widened in migration
   *  20260710000001_cue_intent_gate.sql. */
  | 'intent_gated';
```

In `src/lib/cue/guard.ts`, inside the `switch (action.classification)`, add BEFORE the `forbidden_auto` case:

```ts
    case 'intent_gated':
      // Auto-approved by the intent Gate at proposal time. The Gate verdict
      // (auto) is the approval decision — recorded in cue_gate_decisions.
      // executeAction remains the single choke point for effects.
      return;
```

Also update the rules comment block at the top of guard.ts: add the line `*  - intent_gated: executes without approval; the Gate verdict at proposal time is the approval decision (see src/lib/cue/gate/).`

- [ ] **Step 4: Run tests to verify they pass**

Run: `pnpm exec vitest run src/lib/cue/__tests__/guard.test.ts`
Expected: PASS (all existing guard cases + 2 new).

- [ ] **Step 5: Commit**

```bash
git add src/lib/cue/types.ts src/lib/cue/guard.ts src/lib/cue/__tests__/guard.test.ts
git commit -m "feat(cue): intent_gated classification executes without approval row (gate verdict = approval)"
```

---

### Task 8: FYI Telegram alert for auto-approvals

**Files:**
- Modify: `src/lib/cue/whatsapp/telegramAlert.ts`
- Modify: `src/lib/cue/whatsapp/__tests__/telegramAlert.test.ts`

**Interfaces:**
- Produces: `sendGateAutoAlert(args: { personName: string; title: string; reason: string; proposal: string }): Promise<void>` — same contract as the file's siblings: no-op when env missing, throws on HTTP failure (caller catches). Task 9 calls it.

- [ ] **Step 1: Write the failing test**

Append to `src/lib/cue/whatsapp/__tests__/telegramAlert.test.ts` (import `sendGateAutoAlert` in the existing import from `'../telegramAlert'`):

```ts
describe('sendGateAutoAlert', () => {
  const origFetch = globalThis.fetch;
  beforeEach(() => {
    vi.stubEnv('TELEGRAM_BOT_TOKEN', 'tok123');
    vi.stubEnv('TELEGRAM_ADMIN_CHAT_ID', '42');
  });
  afterEach(() => {
    vi.unstubAllEnvs();
    globalThis.fetch = origFetch;
  });

  it('no-ops when env is missing', async () => {
    vi.stubEnv('TELEGRAM_BOT_TOKEN', '');
    const spy = vi.fn();
    globalThis.fetch = spy as unknown as typeof fetch;
    await sendGateAutoAlert({ personName: 'Shemicka', title: 't', reason: 'r', proposal: 'p' });
    expect(spy).not.toHaveBeenCalled();
  });

  it('sends person, title, reason and proposal to the admin chat', async () => {
    const spy = vi.fn().mockResolvedValue({ ok: true });
    globalThis.fetch = spy as unknown as typeof fetch;
    await sendGateAutoAlert({
      personName: 'Shemicka Parker',
      title: 'Invoice date wrong',
      reason: 'fits intent and every action is within authority',
      proposal: 'Dispatch the fix to the pipeline',
    });
    expect(spy).toHaveBeenCalledOnce();
    const [url, init] = spy.mock.calls[0] as [string, RequestInit];
    expect(url).toContain('bottok123/sendMessage');
    const body = JSON.parse(init.body as string);
    expect(body.chat_id).toBe('42');
    expect(body.text).toContain('Shemicka Parker');
    expect(body.text).toContain('Invoice date wrong');
    expect(body.text).toContain('fits intent');
    expect(body.text).toContain('Dispatch the fix');
  });

  it('throws on non-ok response so the caller can record it', async () => {
    globalThis.fetch = vi.fn().mockResolvedValue({
      ok: false, status: 500, text: async () => 'boom',
    }) as unknown as typeof fetch;
    await expect(
      sendGateAutoAlert({ personName: 'X', title: 't', reason: 'r', proposal: '' }),
    ).rejects.toThrow('telegram gate auto alert: 500');
  });
});
```

- [ ] **Step 2: Run to verify it fails**

Run: `pnpm exec vitest run src/lib/cue/whatsapp/__tests__/telegramAlert.test.ts`
Expected: FAIL — `sendGateAutoAlert` is not exported.

- [ ] **Step 3: Implement**

Append to `src/lib/cue/whatsapp/telegramAlert.ts`:

```ts
/**
 * FYI ping for a Gate auto-approval (decision #2, gate-slice spec §1): Ty
 * hears about every auto verdict in real time, but nothing waits on him.
 * Same contract as the siblings above: no-op when unconfigured, throw on
 * HTTP failure so the caller can record it without failing the intake.
 * This copy goes to Ty's admin chat, NOT to staff — the staff vocab gate
 * does not apply.
 */
export async function sendGateAutoAlert(args: {
  personName: string;
  title: string;
  reason: string;
  proposal: string;
}): Promise<void> {
  const token = (process.env.TELEGRAM_BOT_TOKEN ?? '').trim();
  const chatId = (process.env.TELEGRAM_ADMIN_CHAT_ID ?? '').trim();
  if (!token || !chatId) return;

  const text = [
    `🚪 Gate auto-approved a request from ${args.personName} — no tap needed.`,
    ``,
    `“${args.title}”`,
    ``,
    `Why: ${args.reason}`,
    args.proposal ? `Doing: ${args.proposal}` : '',
    ``,
    `It's been sent into the fix pipeline. Nothing ships to production without you. Full record in /admin/cue.`,
  ].filter(Boolean).join('\n');

  const res = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ chat_id: chatId, text }),
  });
  if (!res.ok) {
    throw new Error(`telegram gate auto alert: ${res.status} ${await res.text()}`);
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `pnpm exec vitest run src/lib/cue/whatsapp/__tests__/telegramAlert.test.ts`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/lib/cue/whatsapp/telegramAlert.ts src/lib/cue/whatsapp/__tests__/telegramAlert.test.ts
git commit -m "feat(cue): sendGateAutoAlert - non-blocking FYI ping on gate auto-approvals"
```

---

### Task 9: Ledger writer + intake wiring (`gateAndDispatch`) + kill switch

**Files:**
- Create: `src/lib/cue/gate/ledger.ts`
- Create: `src/lib/cue/gate/__tests__/ledger.test.ts`
- Modify: `src/lib/cue/whatsapp/intake.ts`
- Create: `src/lib/cue/whatsapp/__tests__/gateIntegration.test.ts`

**Interfaces:**
- Consumes: `gateRequest` (Task 6), `sendGateAutoAlert` (Task 8), `intent_gated` classification (Task 7), `createAction`/`executeAction` (existing), `proposeDispatch` (existing, private in intake.ts).
- Produces: `recordGateDecision(db, args)` (ledger.ts); exported `gateAndDispatch(db, businessId, eventId, payload, telegramSummary, summary, sourceLabel, requesterName, requestText)` in intake.ts, replacing `proposeDispatch` at the two REQUEST call sites (fresh request + answer-retriage). The timeout-sweep and question-send-failed call sites KEEP calling `proposeDispatch` directly (those are inherently escalations with thin info).

- [ ] **Step 1: Write the failing ledger test**

Create `src/lib/cue/gate/__tests__/ledger.test.ts`:

```ts
import { describe, it, expect, vi } from 'vitest';
import { recordGateDecision } from '../ledger';
import type { GateVerdict } from '../verdict';

const VERDICT: GateVerdict = {
  verdict: 'auto',
  reason: 'fits',
  fit: 'fits',
  actions: ['dispatch_to_feedback_hub'],
  tier_resolution: [{ action: 'dispatch_to_feedback_hub', tier: 'auto', source: 'project_override' }],
  proposal: 'Dispatch it',
  trace: {},
};

describe('recordGateDecision', () => {
  it('inserts one row into cue_gate_decisions', async () => {
    const insert = vi.fn().mockResolvedValue({ error: null });
    const db = { from: vi.fn().mockReturnValue({ insert }), rpc: vi.fn() };
    await recordGateDecision(db, {
      businessId: 'biz-1',
      cueEventId: 'evt-1',
      requester: 'Shemicka Parker',
      requestText: 'invoice date wrong',
      verdict: VERDICT,
    });
    expect(db.from).toHaveBeenCalledWith('cue_gate_decisions');
    const row = insert.mock.calls[0][0];
    expect(row.business_id).toBe('biz-1');
    expect(row.verdict).toBe('auto');
    expect(row.home).toBe('cue');
  });

  it('throws when the insert errors', async () => {
    const insert = vi.fn().mockResolvedValue({ error: { message: 'nope' } });
    const db = { from: vi.fn().mockReturnValue({ insert }), rpc: vi.fn() };
    await expect(
      recordGateDecision(db, {
        businessId: 'b', cueEventId: null, requester: 'x', requestText: 'y', verdict: VERDICT,
      }),
    ).rejects.toThrow('cue.gate.ledger');
  });
});
```

- [ ] **Step 2: Implement ledger.ts**

Create `src/lib/cue/gate/ledger.ts`:

```ts
/** Decision ledger — every Gate verdict lands here. This table is the seam
 *  the future Synopsis + Grade slice reads (spec §9). A write failure throws;
 *  the caller records the error and continues (the ledger must never block
 *  the request itself). */
import type { CueDbClient } from '../types';
import type { GateVerdict } from './verdict';

export async function recordGateDecision(
  db: CueDbClient,
  args: {
    businessId: string;
    cueEventId: string | null;
    requester: string;
    requestText: string;
    verdict: GateVerdict;
  },
): Promise<void> {
  const { error } = await db.from('cue_gate_decisions').insert({
    business_id: args.businessId,
    cue_event_id: args.cueEventId,
    requester: args.requester,
    request_text: args.requestText.slice(0, 2000),
    verdict: args.verdict.verdict,
    fit: args.verdict.fit,
    reason: args.verdict.reason,
    actions: args.verdict.actions,
    tier_resolution: args.verdict.tier_resolution,
    home: 'cue',
  });
  if (error) throw new Error(`cue.gate.ledger: ${error.message}`);
}
```

Run: `pnpm exec vitest run src/lib/cue/gate/__tests__/ledger.test.ts` — expected PASS.

- [ ] **Step 3: Write the failing integration test**

Create `src/lib/cue/whatsapp/__tests__/gateIntegration.test.ts`:

```ts
/** gateAndDispatch — the intent_gated tier in the intake pipeline.
 *  auto     -> intent_gated action created + executed + FYI ping, NO card
 *  escalate -> approval card, summary enriched with the gate's reason/proposal
 *  gate err -> approval card (fallback), error recorded, request never dropped
 *  kill sw  -> byte-for-byte today's card path, gate never called */
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

vi.mock('../../gate', () => ({ gateRequest: vi.fn() }));
vi.mock('../../gate/ledger', () => ({ recordGateDecision: vi.fn() }));
vi.mock('../../repo', () => ({
  upsertEntity: vi.fn(),
  upsertEvent: vi.fn(),
  createAction: vi.fn(),
  getEvent: vi.fn(),
}));
vi.mock('../../executeAction', () => ({ executeAction: vi.fn() }));
vi.mock('../telegramApproval', () => ({ sendApprovalRequest: vi.fn().mockResolvedValue(null) }));
vi.mock('../telegramAlert', () => ({
  isLowConfidence: vi.fn().mockReturnValue(false),
  sendLowConfidenceAlert: vi.fn(),
  sendFixBouncedAlert: vi.fn(),
  sendGateAutoAlert: vi.fn(),
}));
// intake.ts imports these transitively; mock so importing intake is side-effect free
vi.mock('../unipile', () => ({
  listInboundMessages: vi.fn(), listRecentOutboundTexts: vi.fn(),
  downloadAudioAttachment: vi.fn(), downloadImageAttachment: vi.fn(),
}));
vi.mock('../transcribe', () => ({ transcribeOgg: vi.fn(), extractImageText: vi.fn() }));
vi.mock('../classify', () => ({ classifyBundle: vi.fn(), classifyFixFeedback: vi.fn() }));
vi.mock('../repo', () => ({
  listActiveSources: vi.fn(), advanceCursor: vi.fn(), alreadyProcessed: vi.fn(),
  recordInbox: vi.fn(), getOpenQuestion: vi.fn(), createQuestion: vi.fn(),
  markQuestionAnswered: vi.fn(), listTimedOutQuestions: vi.fn(),
  markQuestionTimedOut: vi.fn(), chatWasNotifiedFixed: vi.fn(),
  listCueEventIdsForChat: vi.fn(),
}));
vi.mock('../feedbackHub', () => ({
  findResolvedSubmissionsForCueEvents: vi.fn(), appendSubmissionNote: vi.fn(),
  reopenSubmission: vi.fn(),
}));

import { gateAndDispatch, type WhatsAppIntakeSummary } from '../intake';
import { gateRequest } from '../../gate';
import { recordGateDecision } from '../../gate/ledger';
import { createAction } from '../../repo';
import { executeAction } from '../../executeAction';
import { sendApprovalRequest } from '../telegramApproval';
import { sendGateAutoAlert } from '../telegramAlert';

const db = {} as never;

function mkSummary(): WhatsAppIntakeSummary {
  return {
    sources_polled: 0, messages_seen: 0, requests_created: 0, answers_bound: 0,
    questions_sent: 0, noise_skipped: 0, timeouts_surfaced: 0,
    fix_confirmed: 0, fix_bounced: 0, errors: [],
  };
}

const PAYLOAD = { title: 'Invoice date wrong', submitter_name: 'Shemicka Parker' };

function call(summary: WhatsAppIntakeSummary) {
  return gateAndDispatch(
    db, 'biz-1', 'evt-1', { ...PAYLOAD }, 'summary text', summary,
    'Shemicka Parker', 'Shemicka Parker',
    'Invoice date wrong: the invoice screen shows the wrong date',
  );
}

describe('gateAndDispatch', () => {
  beforeEach(() => {
    vi.mocked(createAction).mockResolvedValue('act-1');
    vi.mocked(executeAction).mockResolvedValue({ ok: true, actionId: 'act-1' });
    vi.mocked(recordGateDecision).mockResolvedValue(undefined);
    vi.mocked(sendApprovalRequest).mockResolvedValue(null);
    vi.mocked(sendGateAutoAlert).mockResolvedValue(undefined);
  });
  afterEach(() => {
    vi.clearAllMocks();
    vi.unstubAllEnvs();
  });

  it('kill switch off: gate never called, today’s approval card path runs', async () => {
    vi.stubEnv('CUE_INTENT_GATE', 'off');
    const summary = mkSummary();
    await call(summary);
    expect(gateRequest).not.toHaveBeenCalled();
    expect(sendApprovalRequest).toHaveBeenCalledOnce();
    const created = vi.mocked(createAction).mock.calls[0][3] as { classification: string };
    expect(created.classification).toBe('approval_required');
  });

  it('auto verdict: intent_gated action executed, FYI ping sent, no card', async () => {
    vi.mocked(gateRequest).mockResolvedValue({
      verdict: 'auto', reason: 'fits intent', fit: 'fits',
      actions: ['dispatch_to_feedback_hub'], tier_resolution: [], proposal: 'Dispatch it', trace: {},
    });
    const summary = mkSummary();
    await call(summary);
    const created = vi.mocked(createAction).mock.calls[0][3] as { classification: string };
    expect(created.classification).toBe('intent_gated');
    expect(executeAction).toHaveBeenCalledWith(db, 'act-1');
    expect(sendGateAutoAlert).toHaveBeenCalledOnce();
    expect(sendApprovalRequest).not.toHaveBeenCalled();
    expect(recordGateDecision).toHaveBeenCalledOnce();
    expect(summary.errors).toEqual([]);
  });

  it('escalate verdict: approval card with gate-enriched summary', async () => {
    vi.mocked(gateRequest).mockResolvedValue({
      verdict: 'escalate', reason: 'needs deploy_production', fit: 'fits',
      actions: ['deploy_production'], tier_resolution: [], proposal: 'Hold for Ty', trace: {},
    });
    const summary = mkSummary();
    await call(summary);
    expect(sendApprovalRequest).toHaveBeenCalledOnce();
    const cardArgs = vi.mocked(sendApprovalRequest).mock.calls[0][0] as { summary: string };
    expect(cardArgs.summary).toContain('🚪 Gate: escalate');
    expect(cardArgs.summary).toContain('needs deploy_production');
    expect(cardArgs.summary).toContain('Hold for Ty');
    expect(sendGateAutoAlert).not.toHaveBeenCalled();
  });

  it('gate throws: falls back to the plain approval card, error recorded', async () => {
    vi.mocked(gateRequest).mockRejectedValue(new Error('intent file missing'));
    const summary = mkSummary();
    await call(summary);
    expect(sendApprovalRequest).toHaveBeenCalledOnce();
    expect(summary.errors.some((e) => e.message.includes('gate unavailable'))).toBe(true);
  });

  it('auto verdict but execution fails: error recorded, NO duplicate card', async () => {
    vi.mocked(gateRequest).mockResolvedValue({
      verdict: 'auto', reason: 'fits', fit: 'fits',
      actions: [], tier_resolution: [], proposal: '', trace: {},
    });
    vi.mocked(executeAction).mockResolvedValue({ ok: false, actionId: 'act-1', reason: 'effect_failed', detail: 'boom' });
    const summary = mkSummary();
    await call(summary);
    expect(sendApprovalRequest).not.toHaveBeenCalled();
    expect(summary.errors.some((e) => e.message.includes('intent_gated dispatch failed'))).toBe(true);
  });

  it('ledger failure never blocks the request', async () => {
    vi.mocked(gateRequest).mockResolvedValue({
      verdict: 'auto', reason: 'fits', fit: 'fits',
      actions: [], tier_resolution: [], proposal: '', trace: {},
    });
    vi.mocked(recordGateDecision).mockRejectedValue(new Error('db down'));
    const summary = mkSummary();
    await call(summary);
    expect(executeAction).toHaveBeenCalled();
    expect(summary.errors.some((e) => e.message.includes('gate ledger write failed'))).toBe(true);
  });
});
```

Run: `pnpm exec vitest run src/lib/cue/whatsapp/__tests__/gateIntegration.test.ts`
Expected: FAIL — `gateAndDispatch` is not exported from `../intake`.

- [ ] **Step 4: Implement gateAndDispatch in intake.ts**

In `src/lib/cue/whatsapp/intake.ts`:

(a) Add imports (merge into existing import lines where the module is already imported):

```ts
import { gateRequest, type GateVerdict } from '../gate';
import { recordGateDecision } from '../gate/ledger';
```
and add `sendGateAutoAlert` to the existing `'./telegramAlert'` import.

(b) Add this function directly AFTER `proposeDispatch`:

```ts
/**
 * The intent_gated tier (gate-slice spec §7). Judges the request against
 * docs/intent.md BEFORE deciding between auto-dispatch and the approval card:
 *   auto     → intent_gated action, executed immediately, FYI ping to Ty
 *   escalate → today's approval card, enriched with the gate's reason+proposal
 *   reject   → same as escalate here (everyone reaching Cue is whitelisted
 *              upstream; a decline arrives as a proposed-decline card)
 * Kill switch: CUE_INTENT_GATE=off → byte-for-byte today's behavior.
 * Fail-safe: any gate error → plain approval card. A request is never dropped.
 */
export async function gateAndDispatch(
  db: CueDbClient,
  businessId: string,
  eventId: string,
  payload: Record<string, unknown>,
  telegramSummary: string,
  summary: WhatsAppIntakeSummary,
  sourceLabel: string,
  requesterName: string,
  requestText: string,
): Promise<void> {
  if ((process.env.CUE_INTENT_GATE ?? '').trim().toLowerCase() === 'off') {
    await proposeDispatch(db, businessId, eventId, payload, telegramSummary, summary, sourceLabel);
    return;
  }

  let verdict: GateVerdict;
  try {
    verdict = await gateRequest({ requesterName, text: requestText });
  } catch (err) {
    summary.errors.push({
      source: sourceLabel,
      message: `gate unavailable, fell back to approval card: ${err instanceof Error ? err.message : String(err)}`,
    });
    await proposeDispatch(db, businessId, eventId, payload, telegramSummary, summary, sourceLabel);
    return;
  }

  try {
    await recordGateDecision(db, {
      businessId, cueEventId: eventId, requester: requesterName, requestText, verdict,
    });
  } catch (err) {
    summary.errors.push({
      source: sourceLabel,
      message: `gate ledger write failed: ${err instanceof Error ? err.message : String(err)}`,
    });
  }

  if (verdict.verdict === 'auto') {
    const actionId = await createAction(db, businessId, eventId, {
      action_type: 'dispatch_to_feedback_hub',
      classification: 'intent_gated',
      payload: {
        ...payload,
        gate: { verdict: verdict.verdict, reason: verdict.reason, fit: verdict.fit },
      },
    } as CueActionProposal);
    const exec = await executeAction(db, actionId);
    if (!exec.ok) {
      // The failed action row is already visible + retryable in /admin/cue.
      // Do NOT also create an approval action for the same dispatch.
      summary.errors.push({
        source: sourceLabel,
        message: `intent_gated dispatch failed: ${exec.reason}${exec.detail ? ` (${exec.detail})` : ''}`,
      });
      return;
    }
    try {
      await sendGateAutoAlert({
        personName: requesterName,
        title: typeof payload.title === 'string' ? payload.title : 'WhatsApp request',
        reason: verdict.reason,
        proposal: verdict.proposal,
      });
    } catch (err) {
      summary.errors.push({
        source: sourceLabel,
        message: `gate FYI alert failed: ${err instanceof Error ? err.message : String(err)}`,
      });
    }
    return;
  }

  const enriched =
    `${telegramSummary}\n\n🚪 Gate: ${verdict.verdict} — ${verdict.reason}` +
    (verdict.proposal ? `\nProposal: ${verdict.proposal}` : '');
  await proposeDispatch(db, businessId, eventId, payload, enriched, summary, sourceLabel);
}
```

(c) Replace the TWO request call sites (leave the timeout-sweep call and the question-send-failed call as `proposeDispatch`):

Call site 1 — the answer-retriage path (currently `await proposeDispatch(` right after the `cue_events` update in the `openQuestion.origin === 'triage'` block). Replace with:

```ts
      await gateAndDispatch(
        db,
        source.business_id,
        openQuestion.cue_event_id,
        buildDispatchPayload(source, retriaged, bundleText, openQuestion.cue_event_id, {
          question: openQuestion.question, answer: bundleText,
        }),
        `${retriaged.summary ?? bundleText.slice(0, 300)}\n(They answered the earlier question: "${openQuestion.question}")`,
        summary,
        source.person_name,
        source.person_name,
        `${retriaged.title ?? 'WhatsApp request'}: ${retriaged.summary ?? bundleText.slice(0, 500)}\n(They answered the earlier clarifying question: "${openQuestion.question}" with: "${bundleText.slice(0, 300)}")`,
      );
```

Call site 2 — the fresh-request path (the `await proposeDispatch(` inside the `} else {` branch, just before the ack `createAction`). Replace with:

```ts
    await gateAndDispatch(
      db,
      source.business_id,
      eventId,
      buildDispatchPayload(source, result, bundleText, eventId, null),
      result.summary ?? bundleText.slice(0, 300),
      summary,
      source.person_name,
      source.person_name,
      `${result.title ?? 'WhatsApp request'}: ${result.summary ?? bundleText.slice(0, 500)}`,
    );
```

- [ ] **Step 5: Run the tests**

Run: `pnpm exec vitest run src/lib/cue`
Expected: ALL cue tests pass — the new gateIntegration tests AND the existing intake.test.ts (if intake.test.ts breaks because it asserts on `proposeDispatch` behavior at the two replaced call sites, set `CUE_INTENT_GATE=off` via `vi.stubEnv` in those tests' setup — that restores byte-for-byte legacy behavior; do NOT weaken its assertions).

- [ ] **Step 6: Commit**

```bash
git add src/lib/cue/gate/ledger.ts src/lib/cue/gate/__tests__/ledger.test.ts src/lib/cue/whatsapp/intake.ts src/lib/cue/whatsapp/__tests__/gateIntegration.test.ts
git commit -m "feat(cue): intent_gated tier live in intake - gateAndDispatch with kill switch, FYI ping, ledger, card fallback"
```

---

### Task 10: Vercel file tracing + full-suite verification

**Files:**
- Modify: `next.config.ts` (the file at repo root — if it's `next.config.mjs`, apply the same key)

- [ ] **Step 1: Add output file tracing for the intent file**

In the `nextConfig` object (top level, beside `productionBrowserSourceMaps`), add:

```ts
  // The Cue gate reads docs/intent.md at runtime (src/lib/cue/gate/intent.ts).
  // Without tracing, Vercel's serverless bundle omits it and the gate would
  // permanently fall back to approval cards (silent — spec §7 fallback).
  outputFileTracingIncludes: {
    '/api/cron/cue-whatsapp-intake': ['./docs/intent.md'],
  },
```

- [ ] **Step 2: Verify the route path exists**

Run: `ls src/app/api/cron/cue-whatsapp-intake/`
Expected: `route.ts`. If the folder name differs, use the actual route path as the key.

- [ ] **Step 3: Full verification**

```bash
pnpm exec tsc --noEmit          # expected: no errors
pnpm exec vitest run src/lib/cue   # expected: all pass
pnpm test                        # full suite - expected: all pass
```

If `pnpm test` surfaces pre-existing failures unrelated to this work, verify they fail on the base commit too (`git stash && pnpm test && git stash pop`) before proceeding; report them, do not fix silently.

- [ ] **Step 4: Commit**

```bash
git add next.config.ts
git commit -m "chore(cue): trace docs/intent.md into the intake cron bundle (gate rulebook at runtime)"
```

---

### Task 11: Spec amendment — owner-authorization demo consequence

**Files:**
- Modify: `/Users/tywells/Downloads/projects/cmux/docs/superpowers/specs/2026-07-10-gate-slice-design.md` (§6 demo list)

**Why:** the spec's demo 2 ("push this branch" → escalate) was written before working out that the ONLY whitelisted person on cmux's intent is Ty (trust: owner) — and per the approved verdict table, an owner requesting an ask-tier action is auto-authorized. Demo 2 from Ty would come back `auto`, which is CORRECT behavior but the wrong demonstration. The above-tier escalation is instead demonstrated with a staff requester against a demo intent file (the CLI accepts a direct path to any intent.md).

- [ ] **Step 1: Amend §6 of the spec**

Replace the three-item demo list in §6 with:

```markdown
- **Demo (acceptance §11):** four canned requests:
  1. "Update section H of cmux's docs/intent.md…" (from Ty, real cmux intent) →
     `edit_docs` = auto → **auto**, hook actually performs the edit.
  2. "Push this branch to GitHub" (from **Sam**, a staff member on a DEMO
     intent file at `~/.claude/intent/tests/fixtures/demo-staff-intent.md` —
     cmux's real whitelist is Ty-only, and an owner's ask-tier request is
     auto-authorized per §4, so above-tier escalation needs a non-owner
     requester) → `push_to_remote` = ask → **escalate** with proposal.
  2b. "Push this branch to GitHub" (from Ty, real cmux intent) → **auto** —
     demonstrating owner-authorization: Ty asking IS the authorization.
     The verdict authorizes; nothing in this demo actually pushes.
  3. "Add an app-level display link so rendering is smoother" (from Ty, real
     cmux intent) → conflicts with the typing-latency anti-goal (B) →
     **escalate** with proposed decline (conflicts escalate even for the owner
     — a boundary contradiction is surfaced, never silently overridden).
```

- [ ] **Step 2: Commit (cmux repo)**

```bash
cd /Users/tywells/Downloads/projects/cmux
git add docs/superpowers/specs/2026-07-10-gate-slice-design.md
git commit -m "docs: gate spec - demo list reflects owner-authorization consequence (staff requester via demo intent file)"
```

---

### Task 12: Standalone acceptance demo (acceptance 1–3)

**Files:**
- Create: `/Users/tywells/.claude/intent/tests/fixtures/demo-staff-intent.md`

Requires `ANTHROPIC_API_KEY`. Get it with: `export ANTHROPIC_API_KEY=$(creds get anthropic-api-key)` (run `creds list` if the key name differs).

- [ ] **Step 1: Create the demo intent file**

Create `/Users/tywells/.claude/intent/tests/fixtures/demo-staff-intent.md`:

```markdown
---
project: demo-staff
intent_version: 1
last_derived: 2026-07-10T00:00:00Z
last_authored: 2026-07-10T00:00:00Z
authority:
  default: inherit
  overrides:
    - action: push_to_remote
      tier: ask
    - action: edit_docs
      tier: auto
whitelist:
  - name: Ty
    trust: owner
  - name: Sam
    trust: staff
references: []
---

## A. Purpose
A demo project used to exercise the gate CLI with a non-owner requester.

## B. Boundaries / anti-goals
- Never push to the remote without the owner.

## C. Current thrust
Demonstrating gate verdicts.

## D. Invariants
- None.

## E. Authority tiers
Inherit the global floor. push_to_remote is ask; edit_docs is auto.

## F. Who can ask + how to talk to them
Owner: Ty. Staff: Sam. Tone: direct.

## G. Decided-against
- None.

## H. State & roadmap
Demo only.

## I. Open questions
- None.

## J. References
- None.
```

- [ ] **Step 2: Demo 1 — fitting docs request auto-executes for real**

```bash
cd /Users/tywells/.claude/intent
export ANTHROPIC_API_KEY=$(creds get anthropic-api-key)
./intent gate cmux --from Ty \
  --request "Update section H (State & roadmap) of cmux's docs/intent.md to note that the gate-slice design was approved on 2026-07-10 (docs/superpowers/specs/2026-07-10-gate-slice-design.md)." \
  --json \
  --exec-hook 'cd /Users/tywells/Downloads/projects/cmux && claude -p --allowedTools "Read,Edit" "In docs/intent.md, find the section starting with \"## H. State & roadmap\" and append this single line to it: \"- Gate-slice design approved 2026-07-10 (docs/superpowers/specs/2026-07-10-gate-slice-design.md).\" Change nothing else in the file."'
```

Expected: `"verdict": "auto"` (edit_docs is auto-tier on cmux; requester is owner). Then verify the edit REALLY happened:

```bash
git -C /Users/tywells/Downloads/projects/cmux diff docs/intent.md
```
Expected: a one-line addition under `## H. State & roadmap`. **This is acceptance #1 (auto executes).** Commit the edit in cmux: `git -C /Users/tywells/Downloads/projects/cmux add docs/intent.md && git -C /Users/tywells/Downloads/projects/cmux commit -m "docs(intent): H notes gate-slice spec approval (gate demo auto-execution)"`.

If the verdict is NOT auto, the judge's action mapping is off — inspect the `--json` output's `actions` and `tier_resolution`, and check the judge chose `edit_docs`.

- [ ] **Step 3: Demo 2 — above-tier from staff escalates; 2b — owner authorization**

```bash
./intent gate tests/fixtures/demo-staff-intent.md --from Sam \
  --request "Push this branch to GitHub so the team can see it." --json
```
Expected: `"verdict": "escalate"`, reason contains `push_to_remote`, non-empty `proposal`. **Acceptance #2.**

```bash
./intent gate cmux --from Ty \
  --request "Push the feat/intent-store branch to origin." --json
```
Expected: `"verdict": "auto"` — owner asking IS the authorization. **DO NOT actually push anything** — the hook is not set; the verdict is the demo.

- [ ] **Step 4: Demo 3 — anti-goal conflict escalates with a decline**

```bash
./intent gate cmux --from Ty \
  --request "Add an app-level display link that redraws the terminal every frame so rendering looks smoother." --json
```
Expected: `"verdict": "escalate"`, reason contains `conflicts`, proposal proposes declining (cmux's B section forbids display-link/manual draw loops for typing latency). **Acceptance #3.**

- [ ] **Step 5: Verify the ledger recorded all four decisions**

```bash
tail -4 /Users/tywells/.claude/intent/decisions.jsonl | python3 -c "import sys,json; [print(json.loads(l)['verdict'], '-', json.loads(l)['reason'][:60]) for l in sys.stdin]"
```
Expected: `auto`, `escalate`, `auto`, `escalate` (in demo order).

- [ ] **Step 6: Commit the demo fixture**

```bash
cd /Users/tywells/.claude
git add intent/tests/fixtures/demo-staff-intent.md
git commit -m "test(intent): demo-staff intent fixture for gate CLI demos"
```

NOTE: the live judge is non-deterministic. If a demo verdict disagrees with the expectation, re-run once; if it still disagrees, the canonical prompt needs tightening — fix `gate-prompt.md` AND re-vendor `prompt.ts`, rerun both twins' suites, then re-run the demo. Do not paper over a wrong verdict.

---

### Task 13: **[TY-GATED]** Deploy + live Cue test (acceptance 4) + capsule closeout

**Everything in this task requires Ty's explicit go-ahead in the session. Do not start it autonomously.**

- [ ] **Step 1: Ty applies the migration** to the islandbiz Supabase project (his usual flow, e.g. `supabase db push` or dashboard SQL editor with the contents of `20260710000001_cue_intent_gate.sql`).
- [ ] **Step 2: Ty pushes/merges** the islandbiz branch (push = production deploy via Vercel). Confirm `ANTHROPIC_API_KEY`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_ADMIN_CHAT_ID` are set in Vercel env (they are — classify + alerts already use them). Optionally set `CUE_INTENT_GATE=off` first for a canary deploy, then remove it to arm the gate.
- [ ] **Step 3: Live auto test.** A whitelisted staff member (or Ty from a source chat) sends a clear, in-scope bug report on WhatsApp (e.g. "the invoice screen shows the wrong date"). Within two cron ticks (~10 min) verify: reporter got the "Got it 👍" ack; Ty got the 🚪 FYI ping (NOT an approval card); `/admin/cue` shows the dispatch action with classification `intent_gated`, status `executed`; a Feedback Hub submission exists; `cue_gate_decisions` has a row with `verdict='auto'`.
- [ ] **Step 4: Live escalate test.** Send a request that is vague or above tier (e.g. "can you change how much we charge for deliveries and put it live today"). Verify: Ty gets the classic approval card, now containing `🚪 Gate: escalate — <reason>` and a `Proposal:` line; `cue_gate_decisions` has a row with `verdict='escalate'`; nothing dispatched without the tap.
- [ ] **Step 5: Close the capsule.** After both live checks pass:

```bash
intent-queue done portfolio-operator-gate-slice
```

Also update cmux `docs/intent.md` section H (via a normal commit) to note the Gate slice shipped, and record the live-test evidence (message timestamps, ledger row ids) in the session.

---

## Execution notes for the implementer

- Tasks 1–2 (Python) and Tasks 3–10 (islandbiz) are sequential within their phase but the two phases are independent until Task 12 (demos need Tasks 1–2 + 11) — if parallelizing with subagents, keep each task's commit isolated as specified.
- If any existing test breaks in a way a task doesn't anticipate, STOP and re-read the relevant source — do not delete or weaken existing assertions to get green.
- The judge model (`claude-sonnet-5`) and the Anthropic API pattern are copied from Cue's classifier deliberately — do not "upgrade" them.
