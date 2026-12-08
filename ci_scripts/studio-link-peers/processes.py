"""Two separate SDK processes exchange discovery, tempo and transport on private loopback."""
import json
import math
import os
import select
import subprocess
import sys
import time
from contextlib import ExitStack, contextmanager


@contextmanager
def peer(program):
    with subprocess.Popen([program, "--process-peer"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, bufsize=1) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.stdin.write("quit\n")
                process.stdin.flush()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            if process.returncode != 0:
                raise RuntimeError(f"SDK peer {process.pid} exited with {process.returncode}")


def query(node, command):
    node.stdin.write(command + "\n")
    node.stdin.flush()
    if not select.select([node.stdout], [], [], 3)[0]:
        raise TimeoutError(f"SDK peer {node.pid} did not answer {command}")
    return json.loads(node.stdout.readline())


def snapshot(node, stamp=0):
    return query(node, f"snapshot {stamp}")


def measure(predicate, timeout=8):
    start = time.monotonic()
    while not predicate():
        if time.monotonic() - start >= timeout:
            raise TimeoutError("Expected a state change from the other SDK peer")
        time.sleep(0.01)
    return round((time.monotonic() - start) * 1000, 3)


def transfer(sender, observer, command, field, expected):
    if snapshot(observer)[field] == expected:
        raise ValueError(f"Observer already had {field}={expected}")
    if query(sender, command) != {"committed": True}:
        raise RuntimeError("Sender did not commit")
    return measure(lambda: snapshot(observer)[field] == expected)


def run(program, initial, changed):
    if (initial, changed) != (150, 100):
        raise ValueError("Unexpected MIDI fixture")
    with ExitStack() as stack:
        a = stack.enter_context(peer(program))
        if snapshot(a)["peers"] != 0:
            raise RuntimeError("The first SDK peer did not start alone")
        started = time.monotonic()
        b = stack.enter_context(peer(program))
        if len({os.getpid(), a.pid, b.pid}) != 3:
            raise RuntimeError("Two independent child processes are required")
        measure(lambda: snapshot(a)["peers"] == 1 and snapshot(b)["peers"] == 1, timeout=25)
        report = {"sdk_instances": 2, "sdk_processes": 2, "controller_pid": os.getpid(),
                  "a_pid": a.pid, "b_pid": b.pid, "interface": "lo",
                  "discovery_ms": round((time.monotonic() - started) * 1000, 3),
                  "tempo_a_to_b_bpm": initial, "tempo_b_to_a_bpm": changed}
        report["tempo_a_to_b_ms"] = transfer(a, b, f"tempo {initial}", "bpm", initial)
        report["start_a_to_b_ms"] = transfer(a, b, "start", "playing", True)
        report["stop_b_to_a_ms"] = transfer(b, a, "stop", "playing", False)
        report["tempo_b_to_a_ms"] = transfer(b, a, f"tempo {changed}", "bpm", changed)
        report["start_b_to_a_ms"] = transfer(b, a, "start", "playing", True)
        report["stop_a_to_b_ms"] = transfer(a, b, "stop", "playing", False)

        def aligned():
            first = snapshot(a)
            second = snapshot(b, first["stamp_us"])
            if first["peers"] != 1 or second["peers"] != 1:
                raise RuntimeError("One process lost its peer")
            report.update(peers_observed_by_a=first["peers"], peers_observed_by_b=second["peers"],
                          phase_error_beats=abs(math.remainder(first["phase"] - second["phase"], 4.0)))
            return report["phase_error_beats"] < 0.03

        measure(aligned)
        return report


if __name__ == "__main__":
    print(json.dumps(run(sys.argv[1], float(sys.argv[2]), float(sys.argv[3])), sort_keys=True))
