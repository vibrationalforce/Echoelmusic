"""Match a watch's Play and Stop replies to the paired phone's own command records."""
import json
from pathlib import Path
import sys
import uuid


def verify(watch, phone, run_id):
    run = uuid.UUID(run_id)
    if uuid.UUID(watch["runID"]) != run or uuid.UUID(phone["runID"]) != run:
        raise ValueError("Mismatched simulator run")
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
    verify(json.loads(Path(sys.argv[1]).read_text()), json.loads(Path(sys.argv[2]).read_text()), sys.argv[3])
    print("Both devices confirmed the same Play and Stop commands in order.")
