#!/usr/bin/env python3
"""
Stress test: concurrent socket clients must not spawn one OS thread per
connection, and command handling must stay responsive under load.

Covers the historical beachball: every accepted connection detached a new
NSThread and handled commands synchronously, so N clients piled N
DispatchQueue.main.sync waits onto the main thread. The rewrite handles
connections with DispatchSourceRead (no dedicated threads) and serializes
command execution on one queue.

Usage:
    python3 test_socket_concurrency.py

Requirements:
    - cmux must be running with the socket controller enabled
"""

import concurrent.futures
import os
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cmux import cmux, cmuxError  # noqa: F401  (import proves harness path)

CONNECTIONS = 20
COMMANDS_PER_CONNECTION = 30
# Generous bound: GCD may grow its shared pool a little under load, but the
# old thread-per-connection model added >= CONNECTIONS threads.
MAX_THREAD_GROWTH = 10
# list_workspaces requires main-thread state, so its latency reflects
# main-thread health under load.
MAX_MEAN_LATENCY_S = 0.25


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


def socket_path() -> str:
    return os.environ.get("CMUX_SOCKET_PATH") or os.environ.get("CMUX_SOCKET") or ""


def app_thread_count() -> int:
    """Thread count of the cmux app that owns the control socket."""
    for name in ("cmux DEV", "cmux"):
        try:
            pids = subprocess.run(
                ["pgrep", "-x", name], capture_output=True, text=True
            ).stdout.split()
            if pids:
                out = subprocess.run(
                    ["ps", "-M", pids[0]], capture_output=True, text=True
                ).stdout
                return max(0, len(out.strip().splitlines()) - 1)
        except OSError:
            pass
    return -1


def hammer(connection_index: int) -> list:
    """Open one persistent connection and run many commands; return latencies."""
    latencies = []
    s = socket.socket(socket.AF_UNIX)
    s.connect(socket_path())
    s.settimeout(10)
    f = s.makefile("rb")
    try:
        for i in range(COMMANDS_PER_CONNECTION):
            cmd = b"ping\n" if i % 2 == 0 else b"list_workspaces\n"
            started = time.monotonic()
            s.sendall(cmd)
            line = f.readline()
            if not line:
                raise RuntimeError("connection closed mid-stream")
            if i % 2 == 1:
                # list_workspaces responses may span multiple lines; drain
                # what's immediately available without blocking on more.
                s.setblocking(False)
                try:
                    while True:
                        extra = s.recv(65536)
                        if not extra:
                            break
                except (BlockingIOError, socket.timeout):
                    pass
                finally:
                    s.setblocking(True)
                    s.settimeout(10)
            latencies.append(time.monotonic() - started)
    finally:
        s.close()
    return latencies


def test_concurrent_connections(client: cmux) -> TestResult:
    result = TestResult(
        f"{CONNECTIONS} concurrent socket clients: bounded threads, responsive"
    )
    baseline_threads = app_thread_count()
    if baseline_threads < 0:
        result.failure("could not determine app thread count")
        return result

    peak_threads = baseline_threads
    all_latencies = []
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=CONNECTIONS) as pool:
            futures = [pool.submit(hammer, i) for i in range(CONNECTIONS)]
            # Sample thread count while the storm is in flight.
            for _ in range(10):
                time.sleep(0.3)
                peak_threads = max(peak_threads, app_thread_count())
                if all(f.done() for f in futures):
                    break
            for f in futures:
                all_latencies.extend(f.result())
    except Exception as e:
        result.failure(f"client failure under load: {e}")
        return result

    growth = peak_threads - baseline_threads
    mean_latency = sum(all_latencies) / max(1, len(all_latencies))
    worst = max(all_latencies) if all_latencies else 0.0

    detail = (
        f"threads {baseline_threads}->{peak_threads} (+{growth}), "
        f"{len(all_latencies)} cmds, mean {mean_latency * 1000:.1f}ms, "
        f"worst {worst * 1000:.1f}ms"
    )
    if growth > MAX_THREAD_GROWTH:
        result.failure(f"thread growth exceeds bound: {detail}")
    elif mean_latency > MAX_MEAN_LATENCY_S:
        result.failure(f"commands too slow under load: {detail}")
    else:
        result.success(detail)
    return result


def main() -> int:
    client = cmux()
    client.connect()

    results = [test_concurrent_connections(client)]

    all_passed = True
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        print(f"[{status}] {r.name}: {r.message}")
        if not r.passed:
            all_passed = False

    return 0 if all_passed else 1


if __name__ == "__main__":
    sys.exit(main())
