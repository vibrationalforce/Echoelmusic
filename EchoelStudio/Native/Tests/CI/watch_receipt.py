"""Match a watch's Play and Stop replies to the paired phone's own command records."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid


def fresh_link(state, run_id, field, baseline=0):
    """Only an activated pair observed after this run's last restart counts."""
    seq = state.get("sample")
    return (state.get("runID") == run_id and type(seq) is int and seq > baseline
            and state.get("sessionActivated") is True and state.get("isPaired") is True
            and state.get(field) is True)


def companion_seen(state, run_id, baseline=0):
    """Registration is a startup hint only. The command receipts still decide the test."""
    return any(fresh_link(state, run_id, key, baseline)
               for key in ("watchAppInstalled", "sessionReachable"))


def registration_stalled(state, run_id, baseline):
    """Only before the probe, when the phone still sees neither signal nor any request."""
    return (fresh_link(state, run_id, "isPaired", baseline)
            and state.get("watchAppInstalled") is False
            and state.get("sessionReachable") is False
            and state.get("messages") == [])


def warming_sample(state, run_id, baseline):
    """Allow more startup time only for a live, command-free paired session."""
    messages = state.get("messages")
    if (not fresh_link(state, run_id, "isPaired", baseline) or not isinstance(messages, list)
            or not all(isinstance(m, str) and m.startswith("status ") for m in messages)):
        return None
    return state["sample"]


def warm_pair(watch, bundle, marker, phone_pid, phone_state, run_id, budget):
    """Wait for two Watch-verified replies. A phone-side 'ready' is never enough."""
    if budget not in (180, 360) or phone_pid <= 0:
        raise ValueError("Invalid warm-up budget or phone PID")
    baseline = warming_sample(json.loads(phone_state.read_text()), run_id, 0)
    if baseline is None:
        raise ValueError("Unpaired phone or unexpected command before warm-up")
    nonce = str(uuid.uuid4()).upper()
    launch = subprocess.run(
        ["xcrun", "simctl", "launch", "--terminate-running-process", watch, bundle,
         "--warm-watch-transport", nonce, str(budget)],
        check=True, stdout=subprocess.PIPE, text=True, timeout=60)
    # Job 158077968653 lost 9 s of the final 360 s window to launch. The
    # phone received 19 expired polls and a single ready poll at the cutoff.
    # Charge launch separately and check the nonce once at the deadline.
    started = time.monotonic()
    name, _, raw_pid = launch.stdout.strip().rpartition(": ")
    if name != bundle or not raw_pid.isdecimal() or int(raw_pid) in (0, phone_pid):
        raise ValueError("Unexpected Watch launch result")
    watch_pid = int(raw_pid)
    previous, next_sample = baseline, 160
    print("Waiting for two fresh stopped replies on the same connection.", flush=True)
    while True:
        os.kill(phone_pid, 0)
        os.kill(watch_pid, 0)
        matched = marker.is_file() and marker.read_text() == nonce
        elapsed = time.monotonic() - started
        due = elapsed >= next_sample or elapsed >= budget
        # A checkpoint and the final decision use ONE observation. A late
        # wake-up must neither bypass freshness nor require two simultaneous ticks.
        if matched or due:
            state = json.loads(phone_state.read_text())
            current = warming_sample(state, run_id, 0)
            if current is None:
                raise ValueError("Unpaired phone or unexpected command before transport")
            if current < previous or (current == previous and due):
                raise ValueError("Phone status is stale during warm-up")
            # A marker between two sampler ticks may wait for the next one,
            # but a timeout without new evidence must never authorize a restart.
            if matched and current > previous:
                print("Watch status round trips confirmed. A new launch must still verify Play and Stop.")
                return True
            if elapsed >= budget:
                return False
            if due:
                previous = current
                print(f"Status-only phone sample {previous} at {elapsed:.0f} s.", flush=True)
                next_sample = (int(elapsed) // 20 + 1) * 20
        remaining = min(next_sample, budget) - (time.monotonic() - started)
        if remaining > 0:
            time.sleep(min(1, remaining))


def verify(watch, phone, run_id):
    run = uuid.UUID(run_id)
    if uuid.UUID(watch["runID"]) != run or uuid.UUID(phone["runID"]) != run:
        raise ValueError("Mismatched simulator run")
    if watch["stage"] == "handshakeFailed":
        detail = "no messages on iPhone" if phone["messages"] == [] else "iPhone received messages"
        entries = [line.split() for line in phone["messages"]]
        def expired(parts):
            if len(parts) != 4 or parts[0] != "status" or parts[2] != "refresh" or not parts[3].startswith("age="):
                return False
            try:
                return float(parts[3][4:]) > 6
            except ValueError:
                return False

        if entries and all(expired(parts) for parts in entries):
            detail = f"iPhone received only expired status requests, count={len(entries)}"
        raise ValueError(f"Watch handshake failed before Play and Stop ({detail})")
    if watch["stage"] != "completed" or watch["passed"] is not True:
        raise ValueError("Watch did not complete Play and Stop")
    if phone["sessionActivated"] is not True or phone["isPaired"] is not True:
        raise ValueError("Phone did not activate a paired session")
    commands = []
    for action, expected in (("play", True), ("stop", False)):
        if watch[action]["playing"] is not expected:
            raise ValueError(f"Unconfirmed state after {action}")
        key = str(uuid.UUID(watch[action]["id"])).upper()
        commands.append((action, key))
    if commands[0][1] == commands[1][1]:
        raise ValueError("Reused command ID")
    # Poll replies can confirm a lost acknowledgement. Only the phone's original
    # command result counts here. An unrelated poll or a send on the watch cannot pass.
    observed = [tuple(line.split()[:2]) for line in phone["messages"]
                if line.split()[:1] in (["play"], ["stop"]) and line.split()[2:3] == ["ready"]]
    if observed != commands:
        raise ValueError("Expected matched, ordered Play and Stop command receipts on the phone")


if __name__ == "__main__":
    if sys.argv[1] == "--warm-pair":
        try:
            ready = warm_pair(sys.argv[2], sys.argv[3], Path(sys.argv[4]), int(sys.argv[5]),
                              Path(sys.argv[6]), sys.argv[7], int(sys.argv[8]))
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print(f"Watch warm-up failed: {error}", file=sys.stderr)
            sys.exit(1)
        # A distinct exit code prevents a failed process from permitting a restart.
        sys.exit(0 if ready else 10)
    if sys.argv[1] == "--warming":
        sample = warming_sample(json.loads(Path(sys.argv[2]).read_text()), sys.argv[3], int(sys.argv[4]))
        if sample is None:
            sys.exit(1)
        print(sample)
        sys.exit(0)
    if sys.argv[1] == "--link":
        state = json.loads(Path(sys.argv[2]).read_text())
        run_id, field, baseline = sys.argv[3], sys.argv[4], int(sys.argv[5])
        if field == "stalled":
            ready = registration_stalled(state, run_id, baseline)
        elif field == "companion":
            ready = companion_seen(state, run_id, baseline)
        else:
            ready = fresh_link(state, run_id, field, baseline)
        sys.exit(0 if ready else 1)
    verify(json.loads(Path(sys.argv[1]).read_text()), json.loads(Path(sys.argv[2]).read_text()), sys.argv[3])
    print("Both devices confirmed the same Play and Stop commands in order.")
