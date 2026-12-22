"""Match a watch's Play and Stop replies to the paired phone's own command records."""
import json
from pathlib import Path
import sys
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
