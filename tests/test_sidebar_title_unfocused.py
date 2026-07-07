#!/usr/bin/env python3
"""
Regression test: terminal title updates must reach the workspace (sidebar)
title while the workspace is NOT focused — including multi-panel (split)
workspaces, where the focused panel drives the workspace title.

Covers TODO P0: "Terminal title updates are suppressed when workspace is not
focused (e.g. Claude Code loading indicator doesn't update in sidebar until
you switch to that tab)". The historical failure mode: updatePanelTitle only
propagated panel titles to the workspace title when panels.count == 1, so any
workspace with a split had a permanently frozen sidebar title.

Usage:
    python3 test_sidebar_title_unfocused.py

Requirements:
    - cmux must be running with the socket controller enabled
"""

import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cmux import cmux, cmuxError


class TestResult:
    def __init__(self, name: str):
        self.name = name
        self.passed = False
        self.message = ""

    def success(self, msg: str = ""):
        self.passed = True
        self.message = msg

    def failure(self, msg: str):
        self.passed = False
        self.message = msg


def wait_for_prompt(client: cmux, timeout: float = 10.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        screen = client.read_screen()
        if screen and "%" in screen or "$" in screen:
            return True
        time.sleep(0.25)
    return False


def workspace_title(client: cmux, workspace_id: str) -> str:
    for _, ws_id, title, _ in client.list_workspaces():
        if ws_id == workspace_id:
            return title
    return ""


def wait_for_title(
    client: cmux, workspace_id: str, expected: str, timeout: float = 6.0
) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if workspace_title(client, workspace_id) == expected:
            return True
        time.sleep(0.25)
    return False


def test_title_propagates_while_unfocused(client: cmux) -> TestResult:
    """Split workspace's sidebar title follows the focused panel's OSC title
    even while another workspace is selected."""
    result = TestResult("Unfocused split workspace title propagates")
    marker = "CMUX-TEST-UNFOCUSED-TITLE"
    created_ws = None
    ws1 = None
    script_path = None
    try:
        ws1 = client.current_workspace()

        # Make it a multi-panel workspace (the historically broken case).
        client.new_split("right")
        time.sleep(1.0)
        if not wait_for_prompt(client):
            result.failure("shell prompt never appeared in new split")
            return result

        # Arrange for the title to be written repeatedly AFTER we switch
        # away, so the OSC arrives while this workspace is unfocused. It must
        # repeat: the shell prompt resets the title after each command, so a
        # one-shot title write is visible only for milliseconds. The loop
        # lives in a temp script with a SHORT /tmp path: `send` to a freshly
        # created surface drops characters past ~30 on a burst, so the typed
        # command must stay short, and we verify the echo before trusting it.
        script = tempfile.NamedTemporaryFile(
            mode="w", suffix=".sh", prefix="ct-", dir="/tmp", delete=False
        )
        script.write(
            "sleep 2\n"
            "while :; do\n"
            f"  printf '\\033]0;{marker}\\007'\n"
            "  sleep 0.2\n"
            "done\n"
        )
        script.close()
        script_path = script.name
        command = f"sh {script_path}"

        landed = False
        for _ in range(3):
            client.send(command + "\n")
            time.sleep(0.75)
            if command in client.read_screen():
                landed = True
                break
            client.send_ctrl_c()
            time.sleep(0.5)
        if not landed:
            result.failure(f"could not type '{command}' intact after 3 tries")
            return result

        # Switch away before the title fires.
        created_ws = client.new_workspace()
        time.sleep(0.5)
        client.select_workspace(created_ws)
        time.sleep(0.5)
        current = client.current_workspace()
        if current == ws1:
            result.failure("workspace switch did not take effect")
            return result

        # The title must land on the unfocused workspace within a few seconds.
        if wait_for_title(client, ws1, marker):
            result.success(f"title '{marker}' visible while unfocused")
        else:
            result.failure(
                f"title stuck at '{workspace_title(client, ws1)}' — "
                "unfocused workspace title did not update"
            )
        return result
    except cmuxError as e:
        result.failure(f"cmux error: {e}")
        return result
    finally:
        try:
            if ws1:
                client.select_workspace(ws1)
                client.send_ctrl_c()
        except Exception:
            pass
        if created_ws:
            try:
                client.close_workspace(created_ws)
            except Exception:
                pass
        if script_path:
            try:
                os.unlink(script_path)
            except OSError:
                pass


def main() -> int:
    client = cmux()
    client.connect()

    results = [test_title_propagates_while_unfocused(client)]

    all_passed = True
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        print(f"[{status}] {r.name}: {r.message}")
        if not r.passed:
            all_passed = False

    return 0 if all_passed else 1


if __name__ == "__main__":
    sys.exit(main())
