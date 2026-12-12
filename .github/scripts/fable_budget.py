"""One fixed ledger on GitHub for the founder's December 2026 review campaign."""

import base64
import hashlib
from http.client import HTTPSConnection
import json
import re
from urllib.parse import quote

CAMPAIGN = "uvf-2026-12-10"
LIMIT = 100_000_000  # integer micro-USD, lifetime of this campaign
INPUT_RATE, OUTPUT_RATE = 8, 40
MAX_OUTPUT = 4096
# count_tokens is an estimate. Hold enough for the entire 1M context at the
# standard global input price, plus the enforced output bound. Release on usage.
CONTEXT_BOUND = 1_048_576
HOLD = CONTEXT_BOUND * INPUT_RATE + MAX_OUTPUT * OUTPUT_RATE
BRANCH = "budget/uvf-2026-12-10"
PATH = "/repos/vibrationalforce/Echoelmusic/contents/fable-budget.json"
PRIORITIES = ("blocker", "regression", "improvement")
REPO = re.compile(r"vibrationalforce/[a-z0-9][a-z0-9_-]{0,99}")
MAX_BYTES = 700_000  # below the Contents API's 1 MB inline-content limit


def integer(value, low, high):
    return type(value) is int and low <= value <= high


def dump(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=True, separators=(",", ":")).encode()


def blob_sha(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()


def identity(task):
    return hashlib.sha256(dump(task)).hexdigest()


def validate(state):
    if (type(state) is not dict or set(state) != {"campaign", "enabled", "opening", "repositories", "tasks"}
            or state["campaign"] != CAMPAIGN or type(state["enabled"]) is not bool
            or not integer(state["opening"], 0, LIMIT)):
        raise ValueError("Unrecognized budget or opening balance.")
    repos = state["repositories"]
    if (type(repos) is not list or not 1 <= len(repos) <= 15
            or any(not isinstance(r, str) or not REPO.fullmatch(r) for r in repos)
            or len(set(repos)) != len(repos)):
        raise ValueError("Invalid participating repositories.")
    tasks = state["tasks"]
    if type(tasks) is not dict:
        raise ValueError("Invalid budget entries.")
    used = state["opening"]
    for key, row in tasks.items():
        if (type(row) is not dict or set(row) != {"task", "priority", "bytes", "status", "amount", "run"}
                or type(row["task"]) is not dict or key != identity(row["task"])
                or row["task"].get("repo") not in repos
                or row["priority"] not in PRIORITIES or not integer(row["bytes"], 1, 32000)
                or row["status"] not in ("queued", "held", "settled", "skipped")
                or not integer(row["amount"], 0, HOLD)
                or (row["status"] == "queued" and (row["amount"] != 0 or row["run"] != ""))
                or (row["status"] != "queued" and not re.fullmatch(r"[1-9][0-9]*", row["run"]))
                or (row["status"] == "skipped" and row["amount"] != 0)
                or (row["status"] == "held" and row["amount"] != HOLD)):
            raise ValueError("Invalid task accounting. Inspect the ledger.")
        used += row["amount"]
    if used > LIMIT:
        raise ValueError("Ledger exceeds the campaign limit.")
    return used


def status(state):
    used = validate(state)
    rows = state["tasks"].values()
    held = sum(r["amount"] for r in rows if r["status"] == "held")
    settled = used - held - state["opening"]
    print(f"campaign={CAMPAIGN} enabled={state['enabled']} limit_micro_usd={LIMIT} "
          f"opening_micro_usd={state['opening']} settled_micro_usd={settled} "
          f"held_micro_usd={held} available_micro_usd={LIMIT - used}")
    for key, row in state["tasks"].items():
        if row["status"] in ("queued", "held"):
            print(f"task={key} status={row['status']} priority={row['priority']} "
                  f"repo={row['task']['repo']} bytes={row['bytes']} run={row['run']}")


class Conflict(Exception):
    """The proposed update was explicitly rejected as stale."""


class GitHubLedger:
    def __init__(self, token):
        if not token:
            raise ValueError("Missing budget ledger credential.")
        self.token = token

    def request(self, method, path, body=None):
        conn = HTTPSConnection("api.github.com", timeout=15)
        try:
            conn.request(method, path, body=None if body is None else dump(body), headers={
                "User-Agent": "Echoelmusic-budget", "Authorization": "Bearer " + self.token,
                "Accept": "application/vnd.github+json", "Content-Type": "application/json",
            })
            response = conn.getresponse()
            if method == "PUT" and response.status == 409:
                raise Conflict
            if response.status != 200:  # no create, redirect, or best-effort fallback
                raise ValueError(f"Budget ledger {method} returned HTTP {response.status}.")
            return json.load(response)
        finally:
            conn.close()

    def read(self):
        item = self.request("GET", PATH + "?ref=" + quote(BRANCH, safe=""))
        if item.get("type") != "file" or item.get("encoding") != "base64":
            raise ValueError("Missing budget ledger content.")
        data = base64.b64decode("".join(item["content"].splitlines()), validate=True)
        if len(data) > MAX_BYTES or blob_sha(data) != item["sha"]:
            raise ValueError("Unexpected budget file size or revision.")
        return item["sha"], json.loads(data)

    def write(self, version, state):
        data = dump(state) + b"\n"
        if len(data) > MAX_BYTES:
            raise ValueError("Ledger full. Preserve the accounting history.")
        item = self.request("PUT", PATH, {"branch": BRANCH, "sha": version,
            "message": "Record Fable campaign budget transition",
            "content": base64.b64encode(data).decode("ascii")})
        if item["content"]["sha"] != blob_sha(data):
            raise ValueError("Unconfirmed budget write. Inspect before resuming.")


def change(ledger, edit):
    for _ in range(5):
        version, state = ledger.read()
        validate(state)
        dirty, result = edit(state)
        if not dirty:
            return result
        validate(state)
        try:
            ledger.write(version, state)
        except Conflict:
            continue
        return result
    raise ValueError("Budget ledger busy. No confirmed transition.")


def enqueue(ledger, task, priority, size):
    key = identity(task)

    def edit(state):
        if task["repo"] not in state["repositories"]:
            raise ValueError("Repository outside this campaign.")
        if key in state["tasks"]:
            return False, key
        state["tasks"][key] = dict(task=task, priority=priority, bytes=size,
                                   status="queued", amount=0, run="")
        return True, key

    return change(ledger, edit)


def next_task(state):
    candidates = ((PRIORITIES.index(row["priority"]), row["bytes"], key)
                  for key, row in state["tasks"].items() if row["status"] == "queued")
    if not (winner := min(candidates, default=None)):
        raise ValueError("No queued review.")
    return winner[-1]


def reserve(ledger, key, run):
    def edit(state):
        if not state["enabled"]:
            raise ValueError("Campaign disabled.")
        if state["tasks"][key]["status"] != "queued":
            raise ValueError("Task already claimed or settled.")
        if any(row["run"] == run for row in state["tasks"].values()):
            raise ValueError("This workflow run already claimed a review.")
        if next_task(state) != key:
            raise ValueError("Higher-ranked review is queued. Use next.")
        if any(row["status"] == "held" for row in state["tasks"].values()):
            raise ValueError("An outstanding review holds the campaign. Check its run.")
        if validate(state) + HOLD > LIMIT:
            raise ValueError("Insufficient campaign budget for a new reservation.")
        state["tasks"][key].update(status="held", amount=HOLD, run=run)
        return True, None

    change(ledger, edit)


def settle(ledger, key, run, amount, *, skipped=False):
    def edit(state):
        row = state["tasks"][key]
        if row["status"] != "held" or row["run"] != run or not integer(amount, 0, HOLD):
            raise ValueError("Reservation mismatch. Keep the hold.")
        row.update(status="skipped" if skipped else "settled", amount=amount)
        return True, None

    change(ledger, edit)
