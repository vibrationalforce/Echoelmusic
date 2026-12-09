#!/usr/bin/env python3
"""Write the device table of docs/beta.html from docs/beta-platforms.json, and refuse a status
that the gates do not carry.

A device is listed as available to testers outside the team only when three gates are YES, each
with evidence: a build reaches testers on that kind of device, the current build passed its device
tests there, and Michael approved giving it out. A closed beta needs the first gate. Code that
compiles for a platform is none of the three.

    python3 scripts/beta_platforms.py           # check: exit 0 when the page matches and every status is carried
    python3 scripts/beta_platforms.py --write   # rewrite the table between the markers
    python3 scripts/beta_platforms.py --selftest
"""
from __future__ import annotations

import html
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "docs" / "beta-platforms.json"
PAGE = ROOT / "docs" / "beta.html"
BEGIN = "<!-- beta-platforms:begin (generated from docs/beta-platforms.json by scripts/beta_platforms.py) -->"
END = "<!-- beta-platforms:end -->"
SCHEMA = "echoelmusic-beta-platforms-v1"
GATES = ("build_reaches_testers", "device_acceptance", "release_approval")
GATE_STATES = {"YES", "NO", "NOT_TESTED"}
STATUS_NEEDS = {
    "AVAILABLE": GATES,
    "CLOSED_BETA": ("build_reaches_testers",),
    "NOT_SUPPORTED": (),
    "NONE": (),
}
# A tripwire, not a proof: words that read as "anyone can install it now". Only an AVAILABLE row
# may say them. Entities are decoded and whole words compared, so "Open&nbsp;beta" is caught and
# "Republic" is not.
OPEN_WORDS = re.compile(r"\b(public|open beta|open to|available (?:now|to|for|in|on)|everyone|anyone|install now|download|app store)\b")
INVISIBLE = re.compile("[\u200b-\u200f\u2060\ufeff]")


def plain(text: str) -> str:
    return " ".join(INVISIBLE.sub("", html.unescape(text)).split()).lower()


def has_evidence(entry: dict) -> bool:
    """Evidence is at least three words, after invisible characters are dropped."""
    return len(plain(str(entry.get("evidence", ""))).split()) >= 3


def problems(data: dict) -> list[str]:
    found: list[str] = []
    if data.get("schema") != SCHEMA:
        found.append(f"schema is not {SCHEMA}")
    rows = data.get("platforms")
    if not isinstance(rows, list) or not rows:
        return found + ["no platforms"]
    seen: set[str] = set()
    for row in rows:
        if not isinstance(row, dict):
            found.append(f"a platform is not an object: {row!r}")
            continue
        rid = str(row.get("id", "?"))
        if rid in seen:
            found.append(f"{rid}: id appears twice")
        seen.add(rid)
        texts = [row.get(key) for key in ("device", "status_text", "how_text")]
        if not all(isinstance(t, str) and plain(t) for t in texts):
            found.append(f"{rid}: device, status_text and how_text must be non-empty text")
            continue
        status = row.get("status")
        if not isinstance(status, str) or status not in STATUS_NEEDS:
            found.append(f"{rid}: status {status!r} is not one of {sorted(STATUS_NEEDS)}")
            continue
        gates = row.get("gates")
        if not isinstance(gates, dict):
            found.append(f"{rid}: gates must be an object")
            continue
        for gate in GATES:
            entry = gates.get(gate)
            if not isinstance(entry, dict) or entry.get("state") not in GATE_STATES:
                found.append(f"{rid}: gate {gate} needs a state of {sorted(GATE_STATES)}")
            elif not has_evidence(entry):
                found.append(f"{rid}: gate {gate} has no evidence of at least three words")
        for gate in STATUS_NEEDS[status]:
            entry = gates.get(gate)
            state = entry.get("state") if isinstance(entry, dict) else None
            if state != "YES":
                found.append(f"{rid}: {status} needs {gate} YES, it is {state}")
        if status != "AVAILABLE":
            for word in sorted({m.group(1) for t in texts for m in OPEN_WORDS.finditer(plain(t))}):
                found.append(f"{rid}: says {word!r} without being AVAILABLE")
    return found


def render(data: dict) -> str:
    cell = '<td role="cell">{}</td>'
    lines = [
        BEGIN,
        '            <table class="spec-table" data-layout="stack" role="table">',
        '                <thead role="rowgroup"><tr role="row"><th role="columnheader" scope="col">Device</th>'
        '<th role="columnheader" scope="col">Status</th><th role="columnheader" scope="col">How to get it</th></tr></thead>',
        '                <tbody role="rowgroup">',
    ]
    for row in data["platforms"]:
        cells = "".join(cell.format(row[k]) for k in ("device", "status_text", "how_text"))
        lines.append(f'                <tr role="row" data-status="{row["status"]}">{cells}</tr>')
    lines += ["                </tbody>", "            </table>", "            " + END]
    return "\n".join(lines)


def splice(page: str, table: str) -> str:
    start, stop = page.find(BEGIN), page.find(END)
    if start < 0 or stop < start:
        raise ValueError("beta.html has no beta-platforms markers")
    line_start = page.rfind("\n", 0, start) + 1
    return page[:line_start] + "            " + table + page[stop + len(END):]


def main(argv: list[str]) -> int:
    if "--selftest" in argv:
        return selftest()
    data = json.loads(SOURCE.read_text(encoding="utf-8"))
    found = problems(data)
    for line in found:
        print(f"FAIL {line}")
    if found:
        return 1
    page = PAGE.read_text(encoding="utf-8")
    try:
        wanted = splice(page, render(data))
    except ValueError as error:
        print(f"FAIL {error}")
        return 1
    if "--write" in argv:
        PAGE.write_text(wanted, encoding="utf-8")
        print(f"wrote {len(data['platforms'])} rows into {PAGE.relative_to(ROOT)}")
        return 0
    if wanted != page:
        print("FAIL docs/beta.html differs from docs/beta-platforms.json; run --write")
        return 1
    print(f"OK {len(data['platforms'])} devices; every status is carried by its gates")
    return 0


def selftest() -> int:
    def row(status: str, *yes: str, text: str = "Closed beta") -> dict:
        return {"id": "x", "device": "d", "status": status, "status_text": text, "how_text": "h",
                "gates": {g: {"state": "YES" if g in yes else "NO", "evidence": "measured on a device"} for g in GATES}}

    def check(rows: list[dict]) -> list[str]:
        return problems({"schema": SCHEMA, "platforms": rows})

    def evidence(text: str) -> dict:
        r = row("AVAILABLE", *GATES)
        r["gates"]["release_approval"]["evidence"] = text
        return r

    cases = [
        (check([row("AVAILABLE", *GATES, text="Beta in TestFlight")]) == [], "available with all gates passes"),
        (bool(check([row("AVAILABLE", "build_reaches_testers", "device_acceptance")])), "available without approval fails"),
        (bool(check([row("CLOSED_BETA")])), "closed beta without a build at testers fails"),
        (check([row("CLOSED_BETA", "build_reaches_testers")]) == [], "closed beta with a build at testers passes"),
        (bool(check([row("NONE", text="Open beta now")])), "open wording on a row that is not available fails"),
        (bool(check([row("CLOSED_BETA", "build_reaches_testers", text="Open&nbsp;beta")])), "an entity does not hide open wording"),
        (bool(check([row("NONE", text="Available for everyone")])), "available wording fails"),
        (check([row("NONE", text="Republic of nowhere")]) == [], "a word inside a word is not open wording"),
        (bool(check([evidence(".")])), "one character is not evidence"),
        (bool(check([evidence("\u200b\u200b")])), "invisible characters are not evidence"),
        (bool(check([{**row("NONE"), "gates": "yes"}])), "gates as text are reported, not a crash"),
        (bool(check([{**row("NONE"), "status": ["NONE"]}])), "a status that is not text is reported, not a crash"),
        (bool(check([{**row("NONE"), "status_text": 3}])), "a status_text that is not text is reported, not a crash"),
        (bool(check([row("SOON")])), "an unknown status fails"),
    ]
    cases.append((bool(check([evidence(" ")])), "a gate without evidence fails"))
    page = f"a\n    {BEGIN}\nold\n{END}\nb"
    cases.append((splice(page, "T").startswith("a\n            T\nb"), "splice replaces only the marked table"))
    failed = [name for ok, name in cases if not ok]
    for name in failed:
        print(f"SELFTEST FAIL {name}")
    print(f"selftest {len(cases) - len(failed)}/{len(cases)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
