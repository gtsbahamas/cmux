#!/usr/bin/env python3
"""
Lifecycle test for the floating terminal pane socket API (float.*).

Verifies acceptance criterion #2 of the floating-pane feature:
"floating pane is addressable over the socket API (create/toggle/move/close)
and appears in cmux tree output."

Flow (all in an isolated fresh workspace):
  1. float.get       -> no floating pane yet
  2. float.create    -> returns a surface_ref, terminal type, visible, with a frame
  3. system.tree     -> workspace node's `floating` matches the created pane
  4. float.move      -> frame updates; tree reflects the new frame
  5. float.toggle    -> visibility flips to hidden (pane still present)
  6. float.toggle    -> visibility flips back to visible
  7. float.close     -> pane removed; tree `floating` is null again

Usage:
    python3 tests_v2/test_floating_pane_lifecycle.py
"""

import os
import sys
import time
from typing import Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cmux import cmux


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


def _floating_node(client: cmux, ws_id: str) -> Optional[dict]:
    node = client.workspace_tree_node(ws_id)
    if node is None:
        return None
    return node.get("floating")


def test_floating_lifecycle(client: cmux) -> TestResult:
    result = TestResult("Floating pane socket lifecycle")
    try:
        ws_id = client.new_workspace()
        time.sleep(0.2)

        # 1. No floating pane initially.
        got = client.float_get(workspace=ws_id)
        if got.get("surface_id") is not None or got.get("floating") is not None:
            result.failure(f"Expected no floating pane initially, got {got}")
            return result
        if _floating_node(client, ws_id) is not None:
            result.failure("Tree already reports a floating pane before creation")
            return result

        # 2. Create with an explicit frame.
        created = client.float_create(workspace=ws_id, x=140, y=160, width=720, height=460)
        surface_ref = created.get("surface_ref")
        surface_id = created.get("surface_id")
        if not surface_ref or not surface_id:
            result.failure(f"float.create returned no surface ref/id: {created}")
            return result
        if created.get("type") != "terminal":
            result.failure(f"Expected type=terminal, got {created.get('type')}")
            return result
        if created.get("visible") is not True:
            result.failure(f"Expected visible=true after create, got {created.get('visible')}")
            return result
        frame = created.get("frame") or {}
        if frame.get("width") != 720 or frame.get("height") != 460:
            result.failure(f"Create frame size mismatch: {frame}")
            return result

        # 3. Tree shows the floating pane with matching id/ref.
        node = _floating_node(client, ws_id)
        if node is None:
            result.failure("Tree does not report the floating pane after create")
            return result
        if node.get("id") != surface_id or node.get("ref") != surface_ref:
            result.failure(f"Tree floating id/ref mismatch: {node} vs create {created}")
            return result
        if node.get("visible") is not True or node.get("frame") != frame:
            result.failure(f"Tree floating visible/frame mismatch: {node} vs {frame}")
            return result

        # 4. Move: frame updates and tree reflects it.
        moved = client.float_move(workspace=ws_id, x=260, y=280, width=520, height=360)
        moved_frame = moved.get("frame") or {}
        if moved_frame.get("width") != 520 or moved_frame.get("height") != 360:
            result.failure(f"Move frame size mismatch: {moved_frame}")
            return result
        if moved_frame == frame:
            result.failure("Move did not change the frame")
            return result
        node = _floating_node(client, ws_id)
        if node is None or node.get("frame") != moved_frame:
            result.failure(f"Tree frame not updated after move: {node} vs {moved_frame}")
            return result

        # 5. Toggle -> hidden (still present in tree).
        toggled = client.float_toggle(workspace=ws_id)
        if toggled.get("visible") is not False:
            result.failure(f"Expected visible=false after first toggle, got {toggled.get('visible')}")
            return result
        node = _floating_node(client, ws_id)
        if node is None:
            result.failure("Floating pane disappeared from tree after hide-toggle (should still exist)")
            return result
        if node.get("visible") is not False:
            result.failure(f"Tree visible not false after hide-toggle: {node}")
            return result

        # 6. Toggle -> visible again.
        toggled = client.float_toggle(workspace=ws_id)
        if toggled.get("visible") is not True:
            result.failure(f"Expected visible=true after second toggle, got {toggled.get('visible')}")
            return result

        # 7. Close -> removed from tree.
        closed = client.float_close(workspace=ws_id)
        if closed.get("closed") is not True:
            result.failure(f"float.close did not report closed=true: {closed}")
            return result
        if _floating_node(client, ws_id) is not None:
            result.failure("Tree still reports a floating pane after close")
            return result
        got = client.float_get(workspace=ws_id)
        if got.get("surface_id") is not None:
            result.failure(f"float.get still returns a pane after close: {got}")
            return result

        result.success("create/tree/move/toggle/close all verified via socket")
    except Exception as e:
        result.failure(f"Exception: {e}")
    return result


def run_tests() -> int:
    results = []
    with cmux() as client:
        # Bring the app forward if supported; not required for socket-only checks.
        try:
            client.activate_app()
            time.sleep(0.15)
        except Exception:
            pass
        results.append(test_floating_lifecycle(client))

    print("\nFloating Pane Lifecycle Tests:")
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        msg = f" - {r.message}" if r.message else ""
        print(f"{status}: {r.name}{msg}")

    passed = sum(1 for r in results if r.passed)
    total = len(results)
    if passed == total:
        print("\nAll floating pane lifecycle tests passed!")
        return 0
    print(f"\n{total - passed} test(s) failed")
    return 1


if __name__ == "__main__":
    sys.exit(run_tests())
