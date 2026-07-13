#!/usr/bin/env python3
"""Regression: claude wrapper injects the active account token from the
app-managed account store (Resources/bin/claude, fleet-switcher Task 5).

This test is app-independent: it never touches a running cmux instance or
socket. It runs the repo wrapper script directly (via `bash`) against a stub
`claude` binary placed on PATH, with CMUX_ACCOUNTS_DIR pointed at a temp
directory so the real `~/Library/Application Support/cmux` store is never
read or written.

No CMUX_SURFACE_ID is set, so the wrapper takes its pass-through path
(IN_CMUX == 0) straight to `exec "$REAL_CLAUDE" "$@"` — the stub then prints
whatever CLAUDE_CODE_OAUTH_TOKEN / CMUX_CLAUDE_ACCOUNT it inherited.
"""

import os
import re
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Tuple

sys.path.insert(0, str(Path(__file__).parent))
from cmux import cmuxError


REPO_ROOT = Path(__file__).resolve().parent.parent
WRAPPER_PATH = REPO_ROOT / "Resources" / "bin" / "claude"

STUB_CLAUDE_SCRIPT = """#!/usr/bin/env bash
printf 'TOKEN=%s ACCT=%s\\n' "$CLAUDE_CODE_OAUTH_TOKEN" "$CMUX_CLAUDE_ACCOUNT"
"""

OUTPUT_RE = re.compile(r"^TOKEN=(.*) ACCT=(.*)$")


def _must(cond: bool, msg: str) -> None:
    if not cond:
        raise cmuxError(msg)


def _write_stub_claude(bin_dir: Path) -> Path:
    stub_path = bin_dir / "claude"
    stub_path.write_text(STUB_CLAUDE_SCRIPT)
    mode = stub_path.stat().st_mode
    stub_path.chmod(mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return stub_path


def _parse_stub_output(stdout: str) -> Tuple[str, str]:
    lines = [line for line in stdout.splitlines() if line.strip()]
    _must(len(lines) >= 1, f"stub produced no output: stdout={stdout!r}")
    m = OUTPUT_RE.match(lines[-1])
    _must(m is not None, f"stub output did not match expected format: {lines[-1]!r} (full stdout={stdout!r})")
    return m.group(1), m.group(2)


def _run_wrapper(accounts_dir: Path, stub_bin_dir: Path) -> Tuple[str, str]:
    _must(WRAPPER_PATH.is_file(), f"wrapper not found at {WRAPPER_PATH}")

    env = {
        "PATH": f"{stub_bin_dir}:/usr/bin:/bin",
        "HOME": str(stub_bin_dir.parent),
        "CMUX_ACCOUNTS_DIR": str(accounts_dir),
    }
    # Deliberately omit CMUX_SURFACE_ID so IN_CMUX == 0 (pass-through path).
    proc = subprocess.run(
        ["bash", str(WRAPPER_PATH)],
        capture_output=True,
        text=True,
        env=env,
        timeout=10,
    )
    _must(
        proc.returncode == 0,
        f"wrapper exited {proc.returncode}: stdout={proc.stdout!r} stderr={proc.stderr!r}",
    )
    return _parse_stub_output(proc.stdout)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="cmux-wrapper-token-test-") as tmp:
        tmp_path = Path(tmp)
        stub_bin_dir = tmp_path / "bin"
        stub_bin_dir.mkdir()
        _write_stub_claude(stub_bin_dir)

        # --- Case (a): active pointer + matching token file present -------
        accounts_dir_a = tmp_path / "accounts-present"
        accounts_dir_a.mkdir()
        (accounts_dir_a / "active").write_text("work\n")
        (accounts_dir_a / "work.token").write_text("secret-token-abc123\n")

        token, acct = _run_wrapper(accounts_dir_a, stub_bin_dir)
        _must(token == "secret-token-abc123", f"Case (a): expected token to be injected, got TOKEN={token!r}")
        _must(acct == "work", f"Case (a): expected CMUX_CLAUDE_ACCOUNT=work, got ACCT={acct!r}")
        print("PASS: Case (a) — active pointer + token present -> token injected")

        # --- Case (b): accounts dir absent entirely ------------------------
        accounts_dir_b = tmp_path / "accounts-absent"  # never created
        token, acct = _run_wrapper(accounts_dir_b, stub_bin_dir)
        _must(token == "", f"Case (b): expected no token injected (dir absent), got TOKEN={token!r}")
        _must(acct == "", f"Case (b): expected no account injected (dir absent), got ACCT={acct!r}")
        print("PASS: Case (b) — accounts dir absent -> no-op, falls through to normal login")

        # --- Case (c): active pointer names a missing token file -----------
        accounts_dir_c = tmp_path / "accounts-missing-token"
        accounts_dir_c.mkdir()
        (accounts_dir_c / "active").write_text("ghost\n")
        # Deliberately do NOT create ghost.token.

        token, acct = _run_wrapper(accounts_dir_c, stub_bin_dir)
        _must(token == "", f"Case (c): expected no token injected (token file missing), got TOKEN={token!r}")
        _must(acct == "", f"Case (c): expected no account injected (token file missing), got ACCT={acct!r}")
        print("PASS: Case (c) — active names missing token file -> fail-open, no injection")

    print("PASS: claude wrapper token injection (3/3 cases)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
