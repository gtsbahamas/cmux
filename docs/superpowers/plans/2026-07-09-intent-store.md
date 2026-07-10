# Intent Store Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the per-project Intent Store — a standalone Python tool that parses, validates, and indexes per-repo `docs/intent.md` files (the A–J intent model), plus real intent files for three projects — with zero autonomous action on any live project.

**Architecture:** A language-agnostic tool in `~/.claude/intent/` (a Python package `intentlib/` + an `intent` CLI, mirroring the `creds`/`engram` venv pattern). Intent lives as `docs/intent.md` (YAML frontmatter + A–J markdown sections) in each target repo; a central `~/.claude/intent/index.json` enumerates all projects, derived from the files. Tasks 1–5 build the tool (TDD, pytest). Tasks 6–8 author three real, Ty-reviewed intent files. Task 9 builds the index over them and checks acceptance.

**Tech Stack:** Python 3 (stdlib `argparse` + `pyyaml`), pytest, a venv at `~/.claude/intent/.venv`. Markdown + YAML for the intent files. JSON for the index.

Spec: `docs/superpowers/specs/2026-07-09-intent-store-design.md` (approved 2026-07-09).

## Global Constraints

- **Tool location & repo:** all tool code lives in `~/.claude/intent/` and commits to the `~/.claude` git repo. Intent files live in each *target* repo (`cmux`, `islandbiz-pro-next`, the customer app) and commit there. **Every task states which repo it commits to.**
- **Never build autonomy here.** This slice ships parsing/validation/indexing/authoring only. No task reads intent to *decide* or *act* on a live project.
- **Local test runs are expected** for this Python tool (`pytest` in the venv). The repo rule "never run tests locally" applies to the cmux Swift app, not to this standalone tool.
- **Authority tiers are exactly `auto` | `ask`.** Resolution rule (verbatim): an explicit project override for the action wins; else the action is `ask` if it is in the global floor, else `auto`.
- **The global authority floor is encoded once** at `~/.claude/intent/authority-floor.yaml` with exactly these four always-ask action keys: `send_customer_message`, `deploy_production`, `move_money`, `access_customer_data`. (Plain-language floor: "Never, without Ty: send a customer-facing message, deploy to production, move money, or read/write a customer's data.")
- **Intent files:** `docs/intent.md`, YAML frontmatter (`---` delimited) then one `## X. …` section per field A–J. Frontmatter required keys: `project`, `intent_version`, `last_derived`, `last_authored`, `authority`, `whitelist`. Authored-only sections (never machine-rewritten): **B, E, I**.
- **Central index:** `~/.claude/intent/index.json`, derived from files (files win on conflict).
- **Index discovery:** `index build` scans `<root>/*/docs/intent.md` for each root; default root `~/Downloads/projects`.
- **Commit style:** `feat(intent): …` / `test(intent): …`, each ending with:
  `Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>`

---

### Task 1: Intent parser + project scaffolding

**Files:**
- Create: `~/.claude/intent/intentlib/__init__.py` (empty)
- Create: `~/.claude/intent/intentlib/parse.py`
- Create: `~/.claude/intent/requirements.txt`
- Create: `~/.claude/intent/tests/__init__.py` (empty)
- Create: `~/.claude/intent/tests/fixtures/sample-intent.md`
- Create: `~/.claude/intent/tests/test_parse.py`

**Interfaces:**
- Produces (later tasks rely on these exact names):
  ```python
  SECTION_KEYS = ["A","B","C","D","E","F","G","H","I","J"]
  @dataclass
  class IntentDoc:
      frontmatter: dict
      sections: dict          # {"A": "prose", ... "J": "prose"}
      path: str | None = None
      @property
      def project(self) -> str | None   # frontmatter["project"]
  def parse_intent(text: str, path: str | None = None) -> IntentDoc
  def parse_intent_file(path: str) -> IntentDoc
  ```

- [ ] **Step 1: Scaffold the project + venv.**

Run:
```bash
mkdir -p ~/.claude/intent/intentlib ~/.claude/intent/tests/fixtures
: > ~/.claude/intent/intentlib/__init__.py
: > ~/.claude/intent/tests/__init__.py
printf 'pyyaml>=6\npytest>=7\n' > ~/.claude/intent/requirements.txt
python3 -m venv ~/.claude/intent/.venv
~/.claude/intent/.venv/bin/pip install -q -r ~/.claude/intent/requirements.txt
```
Expected: venv created, pyyaml + pytest installed.

- [ ] **Step 2: Create the shared test fixture** `~/.claude/intent/tests/fixtures/sample-intent.md`:

```markdown
---
project: sample
intent_version: 1
last_derived: 2026-07-09T00:00:00Z
last_authored: 2026-07-09T00:00:00Z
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
references:
  - label: notes
    pointer: docs/notes.md
    access: local
---

## A. Purpose
A sample project for tests.

## B. Boundaries / anti-goals
Never do the forbidden thing.

## C. Current thrust
Testing the parser.

## D. Invariants
Must not break.

## E. Authority tiers
Inherit floor; push_to_remote asks.

## F. Who can ask + how to talk to them
Owner: Ty.

## G. Decided-against
Rejected approach X.

## H. State & roadmap
In progress.

## I. Open questions
Undecided thing.

## J. References
docs/notes.md
```

- [ ] **Step 3: Write the failing test** `~/.claude/intent/tests/test_parse.py`:

```python
from pathlib import Path
import pytest
from intentlib.parse import parse_intent, parse_intent_file, IntentDoc, SECTION_KEYS

FIXTURE = Path(__file__).parent / "fixtures" / "sample-intent.md"

def test_parses_frontmatter():
    doc = parse_intent_file(str(FIXTURE))
    assert doc.project == "sample"
    assert doc.frontmatter["intent_version"] == 1
    assert doc.frontmatter["authority"]["default"] == "inherit"
    overrides = doc.frontmatter["authority"]["overrides"]
    assert {"action": "push_to_remote", "tier": "ask"} in overrides

def test_parses_all_sections():
    doc = parse_intent_file(str(FIXTURE))
    for k in SECTION_KEYS:
        assert k in doc.sections, f"missing section {k}"
    assert doc.sections["A"] == "A sample project for tests."
    assert "forbidden" in doc.sections["B"]

def test_missing_frontmatter_raises():
    with pytest.raises(ValueError):
        parse_intent("## A. Purpose\nno frontmatter here")
```

- [ ] **Step 4: Run test to verify it fails**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_parse.py -v`
Expected: FAIL with `ModuleNotFoundError: No module named 'intentlib.parse'` (or ImportError).

- [ ] **Step 5: Write minimal implementation** `~/.claude/intent/intentlib/parse.py`:

```python
import re
from dataclasses import dataclass
from pathlib import Path
import yaml

SECTION_KEYS = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]
_SECTION_RE = re.compile(r"^##\s+([A-J])\.")


@dataclass
class IntentDoc:
    frontmatter: dict
    sections: dict
    path: str | None = None

    @property
    def project(self) -> str | None:
        return self.frontmatter.get("project")


def _split_sections(body: str) -> dict:
    sections: dict = {}
    current = None
    buf: list[str] = []
    for line in body.splitlines():
        m = _SECTION_RE.match(line)
        if m:
            if current is not None:
                sections[current] = "\n".join(buf).strip()
            current = m.group(1)
            buf = []
        elif current is not None:
            buf.append(line)
    if current is not None:
        sections[current] = "\n".join(buf).strip()
    return sections


def parse_intent(text: str, path: str | None = None) -> IntentDoc:
    if not text.lstrip().startswith("---"):
        raise ValueError("intent file missing YAML frontmatter")
    parts = text.split("---", 2)
    if len(parts) < 3:
        raise ValueError("intent file frontmatter not terminated by ---")
    frontmatter = yaml.safe_load(parts[1]) or {}
    sections = _split_sections(parts[2])
    return IntentDoc(frontmatter=frontmatter, sections=sections, path=path)


def parse_intent_file(path: str) -> IntentDoc:
    return parse_intent(Path(path).read_text(), path=str(path))
```

- [ ] **Step 6: Run test to verify it passes**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_parse.py -v`
Expected: PASS (3 passed).

- [ ] **Step 7: Commit (in `~/.claude`)**

```bash
git -C ~/.claude add intent/
git -C ~/.claude commit -m "feat(intent): intent.md parser + project scaffolding

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: Structure validator

**Files:**
- Create: `~/.claude/intent/intentlib/validate.py`
- Create: `~/.claude/intent/tests/test_validate.py`

**Interfaces:**
- Consumes: `IntentDoc`, `SECTION_KEYS`, `parse_intent` (Task 1).
- Produces:
  ```python
  REQUIRED_FM = ["project","intent_version","last_derived","last_authored","authority","whitelist"]
  AUTHORED = ["B","E","I"]
  def validate(doc: IntentDoc) -> list[str]   # [] when valid; one string per problem
  ```

- [ ] **Step 1: Write the failing test** `~/.claude/intent/tests/test_validate.py`:

```python
from pathlib import Path
from intentlib.parse import parse_intent, parse_intent_file
from intentlib.validate import validate

FIXTURE = Path(__file__).parent / "fixtures" / "sample-intent.md"

def test_valid_fixture_has_no_problems():
    assert validate(parse_intent_file(str(FIXTURE))) == []

def test_missing_section_reported():
    text = FIXTURE.read_text().replace("## G. Decided-against\nRejected approach X.\n", "")
    problems = validate(parse_intent(text))
    assert any("section G" in p for p in problems)

def test_missing_frontmatter_key_reported():
    text = FIXTURE.read_text().replace("whitelist:\n  - name: Ty\n    trust: owner\n", "")
    problems = validate(parse_intent(text))
    assert any("whitelist" in p for p in problems)

def test_empty_authored_section_reported():
    text = FIXTURE.read_text().replace("Never do the forbidden thing.", "")
    problems = validate(parse_intent(text))
    assert any("B" in p for p in problems)
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_validate.py -v`
Expected: FAIL (`ModuleNotFoundError: No module named 'intentlib.validate'`).

- [ ] **Step 3: Write minimal implementation** `~/.claude/intent/intentlib/validate.py`:

```python
from .parse import IntentDoc, SECTION_KEYS

REQUIRED_FM = ["project", "intent_version", "last_derived", "last_authored", "authority", "whitelist"]
AUTHORED = ["B", "E", "I"]
_PLACEHOLDERS = {"", "<!-- TODO -->", "TODO", "TBD"}


def validate(doc: IntentDoc) -> list[str]:
    problems: list[str] = []
    for key in REQUIRED_FM:
        if key not in doc.frontmatter:
            problems.append(f"frontmatter missing '{key}'")
    authority = doc.frontmatter.get("authority")
    if isinstance(authority, dict) and "default" not in authority:
        problems.append("authority.default missing")
    for key in SECTION_KEYS:
        if key not in doc.sections:
            problems.append(f"section {key} missing")
        elif not doc.sections[key].strip():
            problems.append(f"section {key} empty")
    for key in AUTHORED:
        if doc.sections.get(key, "").strip() in _PLACEHOLDERS:
            problems.append(f"authored section {key} not filled")
    return problems
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_validate.py -v`
Expected: PASS (4 passed).

- [ ] **Step 5: Commit (in `~/.claude`)**

```bash
git -C ~/.claude add intent/
git -C ~/.claude commit -m "feat(intent): intent.md structure validator

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: Authority floor + resolver

**Files:**
- Create: `~/.claude/intent/authority-floor.yaml`
- Create: `~/.claude/intent/intentlib/authority.py`
- Create: `~/.claude/intent/tests/test_authority.py`

**Interfaces:**
- Consumes: `IntentDoc` (Task 1).
- Produces:
  ```python
  FLOOR_PATH: Path                       # ~/.claude/intent/authority-floor.yaml
  def load_floor(path=FLOOR_PATH) -> set[str]
  def resolve(doc: IntentDoc, action: str, floor: set[str] | None = None) -> str  # "auto" | "ask"
  ```
- **Note:** `resolve()` implements `default: inherit` semantics — the floor is always the baseline, tightened/loosened only by explicit `overrides`. Other `authority.default` values are reserved for a later slice; all three bootstrap projects use `inherit`.

- [ ] **Step 1: Create the floor data file** `~/.claude/intent/authority-floor.yaml`:

```yaml
# Global authority floor.
# These action keys ALWAYS require Ty unless a project's intent explicitly loosens them.
# Plain-language: never, without Ty — send a customer-facing message, deploy to
# production, move money, or read/write a customer's data.
always_ask:
  - send_customer_message
  - deploy_production
  - move_money
  - access_customer_data
```

- [ ] **Step 2: Write the failing test** `~/.claude/intent/tests/test_authority.py`:

```python
from pathlib import Path
from intentlib.parse import parse_intent_file
from intentlib.authority import resolve, load_floor

FIXTURE = Path(__file__).parent / "fixtures" / "sample-intent.md"

def test_floor_loads_four_keys():
    floor = load_floor()
    assert {"send_customer_message", "deploy_production", "move_money", "access_customer_data"} <= floor

def test_floor_action_inherits_ask():
    doc = parse_intent_file(str(FIXTURE))
    assert resolve(doc, "deploy_production") == "ask"

def test_non_floor_action_defaults_auto():
    doc = parse_intent_file(str(FIXTURE))
    assert resolve(doc, "rename_a_variable") == "auto"

def test_override_tightens_non_floor_action_to_ask():
    doc = parse_intent_file(str(FIXTURE))
    assert resolve(doc, "push_to_remote") == "ask"

def test_override_loosens_action_to_auto():
    doc = parse_intent_file(str(FIXTURE))
    # edit_docs would not be in the floor anyway; assert the override is honored explicitly
    assert resolve(doc, "edit_docs") == "auto"

def test_override_can_loosen_a_floor_action(tmp_path):
    text = FIXTURE.read_text().replace(
        "    - action: edit_docs\n      tier: auto\n",
        "    - action: deploy_production\n      tier: auto\n",
    )
    p = tmp_path / "intent.md"
    p.write_text(text)
    doc = parse_intent_file(str(p))
    assert resolve(doc, "deploy_production") == "auto"
```

- [ ] **Step 3: Run test to verify it fails**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_authority.py -v`
Expected: FAIL (`ModuleNotFoundError: No module named 'intentlib.authority'`).

- [ ] **Step 4: Write minimal implementation** `~/.claude/intent/intentlib/authority.py`:

```python
from pathlib import Path
import yaml
from .parse import IntentDoc

FLOOR_PATH = Path(__file__).resolve().parent.parent / "authority-floor.yaml"


def load_floor(path: Path = FLOOR_PATH) -> set[str]:
    data = yaml.safe_load(Path(path).read_text()) or {}
    return set(data.get("always_ask", []))


def resolve(doc: IntentDoc, action: str, floor: set[str] | None = None) -> str:
    if floor is None:
        floor = load_floor()
    authority = doc.frontmatter.get("authority", {}) or {}
    for override in authority.get("overrides", []) or []:
        if override.get("action") == action:
            return override.get("tier", "ask")
    return "ask" if action in floor else "auto"
```

- [ ] **Step 5: Run test to verify it passes**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_authority.py -v`
Expected: PASS (6 passed).

- [ ] **Step 6: Commit (in `~/.claude`)**

```bash
git -C ~/.claude add intent/
git -C ~/.claude commit -m "feat(intent): global authority floor + per-project tier resolver

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 4: Central index build + read

**Files:**
- Create: `~/.claude/intent/intentlib/index.py`
- Create: `~/.claude/intent/tests/test_index.py`

**Interfaces:**
- Consumes: `parse_intent_file` (Task 1).
- Produces:
  ```python
  def discover(roots: list[str]) -> list[str]          # sorted intent.md paths under <root>/*/docs/intent.md
  def build_index(roots: list[str]) -> dict            # {"projects": [ {name,path,authority_default,authority_overrides,whitelist,last_derived,last_authored}, ... ]}
  def write_index(index: dict, out_path: str) -> None
  def read_index(path: str) -> dict
  def project_path(index: dict, name: str) -> str | None
  ```

- [ ] **Step 1: Write the failing test** `~/.claude/intent/tests/test_index.py`:

```python
from pathlib import Path
from intentlib import index as idx

FIXTURE = Path(__file__).parent / "fixtures" / "sample-intent.md"

def _make_project(root: Path, name: str) -> None:
    d = root / name / "docs"
    d.mkdir(parents=True)
    text = FIXTURE.read_text().replace("project: sample", f"project: {name}")
    (d / "intent.md").write_text(text)

def test_discover_finds_intent_files(tmp_path):
    _make_project(tmp_path, "alpha")
    _make_project(tmp_path, "beta")
    found = idx.discover([str(tmp_path)])
    assert len(found) == 2
    assert all(p.endswith("docs/intent.md") for p in found)

def test_build_index_has_entries(tmp_path):
    _make_project(tmp_path, "alpha")
    index = idx.build_index([str(tmp_path)])
    names = [p["name"] for p in index["projects"]]
    assert names == ["alpha"]
    assert index["projects"][0]["authority_default"] == "inherit"

def test_write_read_roundtrip(tmp_path):
    _make_project(tmp_path, "alpha")
    _make_project(tmp_path, "beta")
    out = tmp_path / "index.json"
    idx.write_index(idx.build_index([str(tmp_path)]), str(out))
    again = idx.build_index([str(tmp_path)])
    assert idx.read_index(str(out)) == again

def test_project_path_lookup(tmp_path):
    _make_project(tmp_path, "alpha")
    index = idx.build_index([str(tmp_path)])
    assert idx.project_path(index, "alpha").endswith("alpha/docs/intent.md")
    assert idx.project_path(index, "missing") is None
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_index.py -v`
Expected: FAIL (`ModuleNotFoundError: No module named 'intentlib.index'`).

- [ ] **Step 3: Write minimal implementation** `~/.claude/intent/intentlib/index.py`:

```python
import json
from pathlib import Path
from .parse import parse_intent_file


def discover(roots: list[str]) -> list[str]:
    found: list[str] = []
    for root in roots:
        for p in sorted(Path(root).glob("*/docs/intent.md")):
            found.append(str(p))
    return found


def build_index(roots: list[str]) -> dict:
    projects = []
    for path in discover(roots):
        doc = parse_intent_file(path)
        authority = doc.frontmatter.get("authority", {}) or {}
        projects.append({
            "name": doc.project,
            "path": path,
            "authority_default": authority.get("default"),
            "authority_overrides": authority.get("overrides", []) or [],
            "whitelist": doc.frontmatter.get("whitelist", []) or [],
            "last_derived": doc.frontmatter.get("last_derived"),
            "last_authored": doc.frontmatter.get("last_authored"),
        })
    return {"projects": projects}


def write_index(index: dict, out_path: str) -> None:
    p = Path(out_path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(index, indent=2, sort_keys=True) + "\n")


def read_index(path: str) -> dict:
    return json.loads(Path(path).read_text())


def project_path(index: dict, name: str) -> str | None:
    for project in index.get("projects", []):
        if project.get("name") == name:
            return project.get("path")
    return None
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_index.py -v`
Expected: PASS (4 passed).

- [ ] **Step 5: Commit (in `~/.claude`)**

```bash
git -C ~/.claude add intent/
git -C ~/.claude commit -m "feat(intent): central index build/read over per-repo intent files

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 5: CLI + wrapper + template

**Files:**
- Create: `~/.claude/intent/template.md`
- Create: `~/.claude/intent/intent.py`
- Create: `~/.claude/intent/intent` (wrapper, `chmod +x`)
- Create: `~/.claude/intent/tests/test_cli.py`

**Interfaces:**
- Consumes: `parse_intent_file`, `SECTION_KEYS` (T1); `validate` (T2); `resolve` (T3); `intentlib.index` (T4).
- Produces the user CLI: `intent template`, `intent validate <path>`, `intent show <project>`, `intent authority <project> <action>`, `intent index build [--root R]... [--out O]`, `intent index list [--out O]`.

- [ ] **Step 1: Create the blank template** `~/.claude/intent/template.md`:

```markdown
---
project: REPLACE_ME
intent_version: 1
last_derived: 1970-01-01T00:00:00Z
last_authored: 1970-01-01T00:00:00Z
authority:
  default: inherit        # inherit the global floor (send_customer_message, deploy_production, move_money, access_customer_data)
  overrides: []           # e.g. { action: push_to_remote, tier: ask } or { action: edit_docs, tier: auto }
whitelist:
  - name: Ty
    trust: owner
references: []            # e.g. { label: "design doc", pointer: "https://…", access: url }
---

## A. Purpose
<!-- what this is, for whom, why it exists -->

## B. Boundaries / anti-goals   <!-- Ty-authored -->
<!-- what it is explicitly NOT; what to never do here -->

## C. Current thrust
<!-- what we're pushing now; what's frozen -->

## D. Invariants
<!-- things that must never break -->

## E. Authority tiers   <!-- Ty-authored; structured copy in frontmatter -->
<!-- what I may do alone vs what always pings Ty -->

## F. Who can ask + how to talk to them
<!-- whitelist, per-person trust, tone -->

## G. Decided-against
<!-- dead ends, don't re-propose, and why -->

## H. State & roadmap
<!-- shipped, in flight, known issues -->

## I. Open questions   <!-- Ty-authored -->
<!-- what Ty hasn't decided yet -->

## J. References
<!-- pointers to docs not in code -->
```

- [ ] **Step 2: Write the failing test** `~/.claude/intent/tests/test_cli.py`:

```python
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PY = ROOT / ".venv" / "bin" / "python"
CLI = ROOT / "intent.py"
FIXTURE = Path(__file__).parent / "fixtures" / "sample-intent.md"

def run(*args, **kw):
    return subprocess.run([str(PY), str(CLI), *args], capture_output=True, text=True, **kw)

def test_template_prints_skeleton():
    r = run("template")
    assert r.returncode == 0
    assert "## A. Purpose" in r.stdout
    assert "REPLACE_ME" in r.stdout

def test_validate_ok():
    r = run("validate", str(FIXTURE))
    assert r.returncode == 0
    assert "OK" in r.stdout

def test_validate_fails_on_broken(tmp_path):
    bad = tmp_path / "intent.md"
    bad.write_text(FIXTURE.read_text().replace("## I. Open questions\nUndecided thing.\n", ""))
    r = run("validate", str(bad))
    assert r.returncode == 1
    assert "FAIL" in r.stdout

def test_authority_resolves_via_path(tmp_path):
    # `show`/`authority`/`meta` accept a direct .md path as the "project" arg
    r = run("authority", str(FIXTURE), "deploy_production")
    assert r.returncode == 0
    assert r.stdout.strip() == "ask"

def test_meta_prints_structured_json():
    r = run("meta", str(FIXTURE))
    assert r.returncode == 0
    data = json.loads(r.stdout)
    assert data["project"] == "sample"
    assert data["whitelist"][0]["name"] == "Ty"
    assert any(o["action"] == "push_to_remote" for o in data["authority"]["overrides"])

def test_index_build_and_list(tmp_path):
    d = tmp_path / "alpha" / "docs"
    d.mkdir(parents=True)
    (d / "intent.md").write_text(FIXTURE.read_text().replace("project: sample", "project: alpha"))
    out = tmp_path / "index.json"
    rb = run("index", "build", "--root", str(tmp_path), "--out", str(out))
    assert rb.returncode == 0 and "indexed 1" in rb.stdout
    rl = run("index", "list", "--out", str(out))
    assert "alpha" in rl.stdout
```

- [ ] **Step 3: Run test to verify it fails**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_cli.py -v`
Expected: FAIL (`intent.py` does not exist → non-zero returncode / assertion errors).

- [ ] **Step 4: Write minimal implementation** `~/.claude/intent/intent.py`:

```python
#!/usr/bin/env python3
import argparse
import json
import sys
from pathlib import Path

from intentlib.parse import parse_intent_file, SECTION_KEYS
from intentlib.validate import validate
from intentlib.authority import resolve
from intentlib import index as idx

DEFAULT_ROOTS = [str(Path.home() / "Downloads" / "projects")]
DEFAULT_INDEX = str(Path.home() / ".claude" / "intent" / "index.json")
TEMPLATE_PATH = Path(__file__).resolve().parent / "template.md"


def _resolve_project_path(project: str, index_path: str) -> str:
    if project.endswith(".md") and Path(project).exists():
        return project
    if Path(index_path).exists():
        index = idx.read_index(index_path)
    else:
        index = idx.build_index(DEFAULT_ROOTS)
    path = idx.project_path(index, project)
    if not path:
        print(f"unknown project: {project}", file=sys.stderr)
        sys.exit(2)
    return path


def cmd_template(args):
    print(TEMPLATE_PATH.read_text())


def cmd_validate(args):
    problems = validate(parse_intent_file(args.path))
    if problems:
        for p in problems:
            print(f"FAIL: {p}")
        sys.exit(1)
    print("OK: valid intent file")


def cmd_show(args):
    path = _resolve_project_path(args.project, args.index)
    doc = parse_intent_file(path)
    print(f"# intent: {doc.project}  ({path})")
    for k in SECTION_KEYS:
        print(f"\n## {k}\n{doc.sections.get(k, '').strip()}")


def cmd_authority(args):
    path = _resolve_project_path(args.project, args.index)
    print(resolve(parse_intent_file(path), args.action))


def cmd_meta(args):
    path = _resolve_project_path(args.project, args.index)
    doc = parse_intent_file(path)
    fm = doc.frontmatter
    print(json.dumps({
        "project": doc.project,
        "authority": fm.get("authority", {}) or {},
        "whitelist": fm.get("whitelist", []) or [],
        "references": fm.get("references", []) or [],
        "last_derived": fm.get("last_derived"),
        "last_authored": fm.get("last_authored"),
    }, indent=2, default=str))   # default=str: YAML parses the ISO stamps into datetime objects


def cmd_index_build(args):
    index = idx.build_index(args.root or DEFAULT_ROOTS)
    idx.write_index(index, args.out)
    print(f"indexed {len(index['projects'])} project(s) -> {args.out}")


def cmd_index_list(args):
    index = idx.read_index(args.out)
    for p in index.get("projects", []):
        print(f"{p['name']}\t{p['path']}")


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="intent")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("template", help="print a blank intent.md skeleton")
    p.set_defaults(func=cmd_template)

    p = sub.add_parser("validate", help="validate an intent.md file")
    p.add_argument("path")
    p.set_defaults(func=cmd_validate)

    p = sub.add_parser("show", help="print a project's full intent")
    p.add_argument("project", help="project name or path to intent.md")
    p.add_argument("--index", default=DEFAULT_INDEX)
    p.set_defaults(func=cmd_show)

    p = sub.add_parser("authority", help="resolve the tier for an action")
    p.add_argument("project", help="project name or path to intent.md")
    p.add_argument("action")
    p.add_argument("--index", default=DEFAULT_INDEX)
    p.set_defaults(func=cmd_authority)

    p = sub.add_parser("meta", help="print a project's machine-critical fields as JSON")
    p.add_argument("project", help="project name or path to intent.md")
    p.add_argument("--index", default=DEFAULT_INDEX)
    p.set_defaults(func=cmd_meta)

    ip = sub.add_parser("index", help="central index commands")
    isub = ip.add_subparsers(dest="icmd", required=True)
    b = isub.add_parser("build")
    b.add_argument("--root", action="append")
    b.add_argument("--out", default=DEFAULT_INDEX)
    b.set_defaults(func=cmd_index_build)
    l = isub.add_parser("list")
    l.add_argument("--out", default=DEFAULT_INDEX)
    l.set_defaults(func=cmd_index_list)

    return ap


def main(argv=None):
    args = build_parser().parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
```

- [ ] **Step 5: Create the wrapper** `~/.claude/intent/intent`:

```bash
#!/bin/bash
# cmux/portfolio intent CLI — runs intent.py in its own venv.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/.venv/bin/python" "$HERE/intent.py" "$@"
```
Then: `chmod +x ~/.claude/intent/intent`

- [ ] **Step 6: Run test to verify it passes**

Run: `cd ~/.claude/intent && .venv/bin/python -m pytest tests/test_cli.py -v`
Expected: PASS (6 passed).

- [ ] **Step 7: Full-suite sanity + smoke the wrapper**

Run:
```bash
cd ~/.claude/intent && .venv/bin/python -m pytest -q
./intent template | head -3
./intent validate tests/fixtures/sample-intent.md
```
Expected: all tests pass; template prints; validate prints `OK`.

- [ ] **Step 8: Commit (in `~/.claude`)**

```bash
git -C ~/.claude add intent/
git -C ~/.claude commit -m "feat(intent): intent CLI (template/validate/show/authority/index) + venv wrapper

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 6: Bootstrap — real intent for `cmux`

**Files:**
- Create: `/Users/tywells/Downloads/projects/cmux/docs/intent.md`

**Interfaces:**
- Consumes: the `intent` CLI (T5) for validation; the template (T5) for shape.
- This is an **authoring task**, not code. Its automated gate is `intent validate`; its human gate is Ty's approval of the authored fields (B/E/I).

- [ ] **Step 1: Assemble the draft.** Read `cmux/CLAUDE.md`, the repo's top-level `README.md`, `git -C <cmux> log --oneline -20`, `~/.claude/flaws/index.md`, and any cmux entries in `~/.claude/memory/projects/resources.json`. From them, draft ALL of A–J into `cmux/docs/intent.md` using `./intent template` as the shape. Fill the derivable fields (A, C, D, G, H) from what you read; propose B/E/I as a first draft. Concrete cmux content to seed from CLAUDE.md: A = "native macOS terminal (Ghostty-embedded) with workspaces, built-in browser, split panes, socket CLI"; D invariants = "tagged builds only; never open an untagged cmux DEV.app; off-main socket handlers for telemetry hot paths; localize all user-facing strings (en+ja); no SessionSnapshotSchema version bump"; G decided-against = "MediaRecorder.pause() for WebM seeking (broken) — use extractByPlayback". Set frontmatter `authority.overrides` to `[{action: push_to_remote, tier: ask}]` and stamp `last_derived`/`last_authored` with the output of `date -u +%Y-%m-%dT%H:%M:%SZ`.

- [ ] **Step 2: Validate the file.**

Run: `~/.claude/intent/intent validate /Users/tywells/Downloads/projects/cmux/docs/intent.md`
Expected: `OK: valid intent file`. If it FAILs, fix the reported sections/keys and re-run.

- [ ] **Step 3: Ty reviews the authored fields.** Present sections **B (anti-goals), E (authority tiers), I (open questions)** to Ty verbatim. Apply his corrections exactly. **Do not mark this task done until Ty has approved B/E/I.** (This is the human gate the spec requires; a subagent cannot self-approve authored intent.)

- [ ] **Step 4: Commit (in the `cmux` repo, on branch `feat/intent-store`)**

```bash
git -C /Users/tywells/Downloads/projects/cmux add docs/intent.md
git -C /Users/tywells/Downloads/projects/cmux commit -m "feat(intent): bootstrap cmux project intent (A–J)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 7: Bootstrap — real intent for `islandbiz-pro-next`

**Files:**
- Create: `/Users/tywells/Downloads/projects/islandbiz-pro-next/docs/intent.md`

**Interfaces:**
- Consumes: the `intent` CLI (T5). Authoring task; automated gate = `intent validate`; human gate = Ty approves B/E/I. This is the richest test — real customers, staff, the Cue whitelist, and money — so it exercises anti-goals, authority tiers, and F (whitelist) hardest.

- [ ] **Step 1: Assemble the draft.** Read `islandbiz-pro-next/CLAUDE.md`, its `README`, `git log --oneline -20`, the Cue spec `docs/superpowers/specs/2026-07-05-cue-whatsapp-intake-design.md`, and the whitelist source (`cue_whatsapp_sources` table / migration `supabase/migrations/20260705000001_create_cue_whatsapp_tables.sql`). Draft A–J into `islandbiz-pro-next/docs/intent.md` from `./intent template`. For **F (whitelist)** capture the real Cue-whitelisted people. For **E**, because this project touches money and customers, keep `authority.default: inherit` (so `send_customer_message`, `deploy_production`, `move_money`, `access_customer_data` all stay `ask`) and add any project-specific tightenings you observe. Stamp `last_derived`/`last_authored` via `date -u +%Y-%m-%dT%H:%M:%SZ`.

- [ ] **Step 2: Validate the file.**

Run: `~/.claude/intent/intent validate /Users/tywells/Downloads/projects/islandbiz-pro-next/docs/intent.md`
Expected: `OK: valid intent file`. Fix and re-run on FAIL.

- [ ] **Step 3: Ty reviews the authored fields (B/E/I) + the F whitelist.** Present them verbatim; apply corrections; **task not done until Ty approves.**

- [ ] **Step 4: Commit (in the `islandbiz-pro-next` repo).** Branch first if on its default branch:

```bash
cd /Users/tywells/Downloads/projects/islandbiz-pro-next
git rev-parse --abbrev-ref HEAD   # note the branch; if it's main/master, run: git checkout -b feat/intent-store
git add docs/intent.md
git commit -m "feat(intent): bootstrap islandbiz-pro-next project intent (A–J)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 8: Bootstrap — real intent for the customer-facing app

**Files:**
- Create: `/Users/tywells/Downloads/projects/<app>/docs/intent.md` where `<app>` is `mobilego` **or** `islandlink` (ask Ty which at task start; default `mobilego`).

**Interfaces:**
- Consumes: the `intent` CLI (T5). Authoring task; gates as Tasks 6–7. Purpose: stress the authority floor on a live money/users product.

- [ ] **Step 1: Confirm the target with Ty** (`mobilego` or `islandlink`), then set `APP=/Users/tywells/Downloads/projects/<chosen>`.

- [ ] **Step 2: Assemble the draft.** Read `$APP/CLAUDE.md`, `README`, `git log --oneline -20`, and any `resources.json` entry. Draft A–J from `./intent template`. Keep `authority.default: inherit`; this project is the one where the floor (`send_customer_message`, `deploy_production`, `move_money`, `access_customer_data` → `ask`) matters most, so do **not** loosen those. Stamp both dates via `date -u +%Y-%m-%dT%H:%M:%SZ`.

- [ ] **Step 3: Validate.**

Run: `~/.claude/intent/intent validate $APP/docs/intent.md`
Expected: `OK`. Fix and re-run on FAIL.

- [ ] **Step 4: Ty reviews B/E/I; task not done until approved.**

- [ ] **Step 5: Commit (in the chosen app's repo; branch first if on default).**

```bash
cd "$APP"
git rev-parse --abbrev-ref HEAD   # if main/master: git checkout -b feat/intent-store
git add docs/intent.md
git commit -m "feat(intent): bootstrap $(basename "$APP") project intent (A–J)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 9: Build the central index + acceptance close-out

**Files:**
- Create: `~/.claude/intent/index.json` (generated)

**Interfaces:**
- Consumes: the three intent files (T6–T8) and the `intent` CLI (T5).

- [ ] **Step 1: Build the index over the real projects.**

Run: `~/.claude/intent/intent index build`
(Default root `~/Downloads/projects` discovers all three `docs/intent.md` files.)
Expected: `indexed 3 project(s) -> ~/.claude/intent/index.json` (3, or more if other repos already carry intent files — confirm the three targets appear).

- [ ] **Step 2: Verify acceptance criteria (spec §11).**

Run:
```bash
cd ~/.claude/intent
./intent index list                                   # =[2]: enumerates the three, derived from files
./intent authority cmux push_to_remote                # =[4]: expect "ask" (cmux tightened)
./intent authority cmux rename_local_var              # expect "auto"
./intent authority <customer-app> deploy_production   # =[4]: expect "ask" (inherits floor)
./intent meta islandbiz-pro-next                      # =[3]: E authority + F whitelist as structured JSON
./intent show islandbiz-pro-next | head -20           # full intent for agent context (prose)
# round-trip (=[2]):
cp index.json /tmp/index.a.json && ./intent index build && diff <(python3 -c "import json,sys;print(json.dumps(json.load(open('index.json')),sort_keys=True))") <(python3 -c "import json,sys;print(json.dumps(json.load(open('/tmp/index.a.json')),sort_keys=True))")
```
Expected: list shows all three; `push_to_remote`→`ask`, `rename_local_var`→`auto`, customer-app `deploy_production`→`ask`; `meta` prints valid JSON with `authority`+`whitelist`; `show` prints sections; round-trip diff is empty.

- [ ] **Step 3: Confirm the human gate held.** Verify each of the three intent files had its B/E/I approved by Ty (Tasks 6–8 Step 3/4). If any authored field was not explicitly approved, that project is **not** done — return to its bootstrap task.

- [ ] **Step 4: Commit the index (in `~/.claude`).**

```bash
git -C ~/.claude add intent/index.json
git -C ~/.claude commit -m "feat(intent): build central index over cmux, islandbiz-pro-next, and the customer app

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

- [ ] **Step 5: Open the tooling PR (in `~/.claude`) and the cmux docs PR.** Push `~/.claude` work and the `cmux` `feat/intent-store` branch; open PRs. Body: link the spec + this plan, list the three bootstrapped projects, paste the Step 2 acceptance output, and note that no autonomous action was built (spine only). End each body with the repo's generated-with line.

---

## Task dependency order

1 → 2 → 3 → 4 → 5 (tool, strictly sequential — each imports the prior). Then 6, 7, 8 are independent of each other (different repos) but all need 5. 9 needs 6+7+8. Suggested execution: 1, 2, 3, 4, 5, 6, 7, 8, 9.

## Explicitly deferred (NOT built here)

The Gate (reading intent to decide), Channels, Executor, Synopsis+Grade, Team Comms, Fleet Awareness — each its own spec → plan → build (spec §12). This plan ships the spine and its tooling only; nothing reads intent to act on a live project.
