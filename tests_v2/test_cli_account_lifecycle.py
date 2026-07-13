#!/usr/bin/env python3
"""Regression: `cmux account` CLI/socket lifecycle (add/list/switch/reorder/remove).

IMPORTANT: `ClaudeAccountStore` persists to a single shared, non-socket-scoped
location (`~/Library/Application Support/cmux/claude-accounts/`), not something
private to the tagged debug instance this test talks to over `CMUX_SOCKET`. Any
cmux build (debug/tagged/release) reads and writes the SAME account registry and
the SAME "active account" pointer. That means this test may be running against a
machine with a real Claude account fleet already configured, and every mutation
here (add/switch/reorder/remove) touches that real, shared state.

This test is written accordingly:
  - All accounts it creates use a run-unique `fleettest-*` name prefix so it can
    never collide with (or be mistaken for) a real account.
  - It snapshots the pre-existing account names and the active account BEFORE
    touching anything, and restores the active pointer in `finally` regardless
    of how far the test got.
  - `account reorder` requires the FULL current set of account names in one call
    (`ClaudeAccountStore.reorder` throws `invalidReorder` otherwise) — so the
    reorder step reorders using [pre-existing accounts in their original
    relative order] + [our three test accounts, reversed], never just the test
    accounts alone.
  - Every test account created is removed in `finally`, even on failure.
"""

import glob
import json
import os
import subprocess
import sys
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional

sys.path.insert(0, str(Path(__file__).parent))
from cmux import cmuxError


SOCKET_PATH = os.environ.get("CMUX_SOCKET", "/tmp/cmux-debug.sock")

# Run-unique suffix (not time-based — avoids same-second collisions across fast
# repeated runs) so this test's accounts can never collide with a real account
# or with a previous run's leftovers.
_RUN_ID = uuid.uuid4().hex[:10]
ACCOUNT_NAMES = [f"fleettest-a-{_RUN_ID}", f"fleettest-b-{_RUN_ID}", f"fleettest-c-{_RUN_ID}"]
# Fake, unmistakably-test tokens. Real Claude OAuth tokens start with
# "sk-ant-oat01-" (see CLI/cmux.swift's account-add prefix warning) so these
# match that shape closely enough to avoid a spurious CLI warning without ever
# being a real credential.
FAKE_TOKENS: Dict[str, str] = {
    name: f"sk-ant-oat01-TEST-{_RUN_ID}-{index}"
    for index, name in enumerate(ACCOUNT_NAMES)
}

ACTIVE_MARKER = "●"  # ● — used for the active account in `account list` text output


def _must(cond: bool, msg: str) -> None:
    if not cond:
        raise cmuxError(msg)


def _find_cli_binary() -> str:
    env_cli = os.environ.get("CMUXTERM_CLI")
    if env_cli and os.path.isfile(env_cli) and os.access(env_cli, os.X_OK):
        return env_cli

    fixed = os.path.expanduser("~/Library/Developer/Xcode/DerivedData/cmux-tests-v2/Build/Products/Debug/cmux")
    if os.path.isfile(fixed) and os.access(fixed, os.X_OK):
        return fixed

    candidates = glob.glob(os.path.expanduser("~/Library/Developer/Xcode/DerivedData/**/Build/Products/Debug/cmux"), recursive=True)
    candidates += glob.glob("/tmp/cmux-*/Build/Products/Debug/cmux")
    candidates = [p for p in candidates if os.path.isfile(p) and os.access(p, os.X_OK)]
    if not candidates:
        raise cmuxError("Could not locate cmux CLI binary; set CMUXTERM_CLI")
    candidates.sort(key=lambda p: os.path.getmtime(p), reverse=True)
    return candidates[0]


def _run_cli_json(
    cli: str,
    args: List[str],
    input_text: Optional[str] = None,
    allow_failure: bool = False,
) -> Optional[Dict[str, Any]]:
    """Run `cli --socket SOCKET_PATH --json <args>`, optionally piping `input_text`
    to stdin (used for `account add ... --token-stdin`). Returns the parsed JSON
    payload, or None if `allow_failure` and the process exited non-zero."""
    cmd = [cli, "--socket", SOCKET_PATH, "--json"] + args
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False, input=input_text)
    if proc.returncode != 0:
        if allow_failure:
            return None
        merged = f"{proc.stdout}\n{proc.stderr}".strip()
        raise cmuxError(f"CLI failed ({' '.join(cmd)}): {merged}")

    try:
        return json.loads(proc.stdout or "{}")
    except Exception as exc:  # noqa: BLE001
        raise cmuxError(f"Invalid JSON output for {' '.join(cmd)}: {proc.stdout!r} ({exc})")


def _run_cli_text(cli: str, args: List[str]) -> str:
    """Run the CLI WITHOUT --json. The active-account marker (● / ○) only exists
    in this human-readable rendering (`renderAccountList` in CLI/cmux.swift),
    not in the --json payload, which uses a boolean `active` field instead."""
    cmd = [cli, "--socket", SOCKET_PATH] + args
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        merged = f"{proc.stdout}\n{proc.stderr}".strip()
        raise cmuxError(f"CLI failed ({' '.join(cmd)}): {merged}")
    return proc.stdout or ""


def _account_add(cli: str, name: str, token: str) -> None:
    # Token goes on stdin via --token-stdin, never in argv — matches the CLI's
    # own contract that the token must never be captured by telemetry/debug
    # logging of commandArgs (see the NOTE above `case "account.add"` in
    # Sources/TerminalController.swift).
    payload = _run_cli_json(cli, ["account", "add", name, "--token-stdin"], input_text=token + "\n")
    _must(payload is not None and payload.get("ok") is True, f"account add {name!r}: expected ok=true, got {payload}")


def _account_list_json(cli: str) -> Dict[str, Any]:
    payload = _run_cli_json(cli, ["account", "list"])
    _must(payload is not None, "account list (json): got no payload")
    return payload  # type: ignore[return-value]  # non-None guaranteed by the check above


def _account_names(cli: str) -> List[str]:
    return [a.get("name") for a in _account_list_json(cli).get("accounts", [])]


def _account_active_name(cli: str) -> Optional[str]:
    for account in _account_list_json(cli).get("accounts", []):
        if account.get("active") is True:
            return account.get("name")
    return None


def _account_switch(cli: str, name: str) -> None:
    payload = _run_cli_json(cli, ["account", "switch", name])
    _must(payload is not None and payload.get("ok") is True, f"account switch {name!r}: expected ok=true, got {payload}")


def _account_remove(cli: str, name: str) -> bool:
    """Best-effort remove; returns True on success, False if the CLI call failed
    (e.g. the account was already gone)."""
    payload = _run_cli_json(cli, ["account", "remove", name], allow_failure=True)
    return payload is not None and payload.get("ok") is True


def main() -> int:
    cli = _find_cli_binary()

    created: List[str] = []
    original_active: Optional[str] = None

    try:
        # ------------------------------------------------------------------
        # Snapshot pre-existing state before touching anything.
        # ------------------------------------------------------------------
        original_active = _account_active_name(cli)
        pre_existing_names = _account_names(cli)
        for name in ACCOUNT_NAMES:
            _must(name not in pre_existing_names, f"test account name {name!r} unexpectedly already exists")

        # ------------------------------------------------------------------
        # Step 1: add
        # ------------------------------------------------------------------
        for name in ACCOUNT_NAMES:
            _account_add(cli, name, FAKE_TOKENS[name])
            created.append(name)

        # ------------------------------------------------------------------
        # Step 2: list — added names present, exactly one active account,
        # and the fake tokens never appear in EITHER output format.
        # ------------------------------------------------------------------
        listed = _account_list_json(cli)
        listed_accounts = listed.get("accounts", [])
        listed_names = [a.get("name") for a in listed_accounts]
        for name in ACCOUNT_NAMES:
            _must(name in listed_names, f"account list (json) missing added account {name!r}: {listed_names}")

        active_accounts = [a for a in listed_accounts if a.get("active") is True]
        _must(len(active_accounts) == 1, f"expected exactly one active account, got {active_accounts}")

        for account in listed_accounts:
            _must(
                not any("token" in str(key).lower() for key in account.keys()),
                f"account list (json) exposes a token-shaped field on {account.get('name')!r}: {list(account.keys())}",
            )

        list_json_text = json.dumps(listed)
        for token in FAKE_TOKENS.values():
            _must(token not in list_json_text, f"fake token leaked into `account list --json` output: {token}")

        text_output = _run_cli_text(cli, ["account", "list"])
        for name in ACCOUNT_NAMES:
            _must(name in text_output, f"account list (text) missing added account {name!r}:\n{text_output}")
        _must(ACTIVE_MARKER in text_output, f"account list (text) missing active marker ({ACTIVE_MARKER}):\n{text_output}")
        for token in FAKE_TOKENS.values():
            _must(token not in text_output, f"fake token leaked into `account list` text output: {token}")

        # ------------------------------------------------------------------
        # Step 3: switch — the active marker moves to the switched account,
        # in both the --json `active` flag and the text rendering.
        # ------------------------------------------------------------------
        switch_target = ACCOUNT_NAMES[1]
        _account_switch(cli, switch_target)
        _must(
            _account_active_name(cli) == switch_target,
            f"account switch {switch_target!r}: active account did not move (now {_account_active_name(cli)!r})",
        )

        text_after_switch = _run_cli_text(cli, ["account", "list"])
        switch_line = next((line for line in text_after_switch.splitlines() if switch_target in line), "")
        _must(
            switch_line.startswith(ACTIVE_MARKER),
            f"active marker did not move to {switch_target!r} in text output:\n{text_after_switch}",
        )

        # ------------------------------------------------------------------
        # Step 4: reorder — `ClaudeAccountStore.reorder` requires exactly the
        # current full set of account names (throws `invalidReorder`
        # otherwise), so the reorder call must include any pre-existing
        # accounts too. Preserve their original relative order and reverse
        # only the three test accounts, so the new order is unambiguous.
        # ------------------------------------------------------------------
        reversed_test_names = list(reversed(ACCOUNT_NAMES))
        full_reorder_names = pre_existing_names + reversed_test_names
        reorder_payload = _run_cli_json(cli, ["account", "reorder"] + full_reorder_names)
        _must(reorder_payload is not None and reorder_payload.get("ok") is True, f"account reorder: expected ok=true, got {reorder_payload}")

        reordered_accounts = sorted(_account_list_json(cli).get("accounts", []), key=lambda a: a.get("order", 0))
        reordered_test_names = [a.get("name") for a in reordered_accounts if a.get("name") in ACCOUNT_NAMES]
        _must(
            reordered_test_names == reversed_test_names,
            f"account reorder did not apply requested order; got {reordered_test_names}, want {reversed_test_names}",
        )

        # ------------------------------------------------------------------
        # Step 5: remove — each removed account disappears from `list`.
        # ------------------------------------------------------------------
        for name in ACCOUNT_NAMES:
            _must(_account_remove(cli, name), f"account remove {name!r} failed")
            created.remove(name)
            remaining_names = _account_names(cli)
            _must(name not in remaining_names, f"account remove {name!r}: still present after removal: {remaining_names}")

        print("PASS: cmux account add/list/switch/reorder/remove lifecycle verified end-to-end")
        return 0

    finally:
        # ------------------------------------------------------------------
        # Cleanup must never mask the real failure above and must restore the
        # shared account store to its pre-test state: remove any test
        # accounts still around, then restore whichever account (if any) was
        # active before this test ran.
        # ------------------------------------------------------------------
        for name in list(created):
            try:
                _account_remove(cli, name)
            except Exception as exc:  # noqa: BLE001
                print(f"WARNING: cleanup failed to remove test account {name!r}: {exc}", file=sys.stderr)

        if original_active:
            try:
                current_names = _account_names(cli)
                if original_active in current_names and _account_active_name(cli) != original_active:
                    _account_switch(cli, original_active)
            except Exception as exc:  # noqa: BLE001
                print(f"WARNING: cleanup failed to restore active account {original_active!r}: {exc}", file=sys.stderr)


if __name__ == "__main__":
    raise SystemExit(main())
