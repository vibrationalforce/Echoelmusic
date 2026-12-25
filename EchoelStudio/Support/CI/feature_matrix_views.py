#!/usr/bin/env python3
"""Render every human view of Studio's feature matrix from the one canonical JSON.

    python3 EchoelStudio/Support/CI/feature_matrix_views.py --write   # regenerate FEATURE_MATRIX.md
    python3 EchoelStudio/Support/CI/feature_matrix_views.py --check   # exit 1 when the file drifted

`FEATURE_MATRIX.json` is the only place a status is written. `FEATURE_MATRIX.md` is this
script's output and is never edited by hand; `check_feature_matrix.py` fails when the two
differ. Stdlib only, deterministic output (sorted counts, fixed column order).
"""
from __future__ import annotations

import json
import re
import sys
from collections import Counter
from pathlib import Path

STUDIO = Path(__file__).resolve().parents[2]
JSON_PATH = STUDIO / "FEATURE_MATRIX.json"
MD_PATH = STUDIO / "FEATURE_MATRIX.md"

DIMENSIONS = (
    ("implementation", "Implementation"),
    ("integration", "Integration"),
    ("automated_tests", "Automated tests"),
    ("independent_validation", "Independent validation"),
    ("device_host_acceptance", "Device / host"),
    ("distribution", "Distribution"),
)


def _cell(text: object) -> str:
    return str(text).replace("|", "\\|").replace("\n", " ").strip()


def _counts(rows: list[dict], key) -> list[tuple[str, int]]:
    return sorted(Counter(key(r) for r in rows).items())


def evidence_link(ref: str, pins: dict) -> str:
    """Keep the evidence label. A suffix identifies an audit slice of the same PR."""
    sha = pins.get(ref) if isinstance(ref, str) and isinstance(pins, dict) else None
    if not isinstance(sha, str) or not re.fullmatch(r"[a-f0-9]{40}", sha):
        raise ValueError(f"unpinned evidence_ref {ref!r}")
    if ref == "main":
        return ref
    match = re.fullmatch(r"pr([1-9][0-9]*)(?:[A-Za-z][A-Za-z0-9]*)?", ref)
    if not match:
        raise ValueError(f"invalid evidence_ref {ref!r}")
    return f"[{ref}](https://github.com/vibrationalforce/Echoelmusic/pull/{match[1]})"


def render(data: dict) -> str:
    rows = data["rows"]
    nar = data["narrative"]
    sem = data["dimension_semantics"]
    out: list[str] = []
    add = out.append

    add("# Echoelmusic Studio — Feature Transparency Matrix")
    add("")
    add("<!-- GENERATED from FEATURE_MATRIX.json by Support/CI/feature_matrix_views.py — do not edit by hand. -->")
    add("")
    for para in nar["preamble"]:
        add(para)
        add("")

    add("## Six dimensions per action")
    add("")
    add(nar["dimensions_intro"])
    add("")
    for key, title in DIMENSIONS:
        add(f"### {title} (`{key}`)")
        add("")
        add("| State | Meaning | Rows |")
        add("|---|---|---:|")
        counts = dict(_counts(rows, lambda r, k=key: r["dimensions"][k]["state"]))
        for state, meaning in sem[key].items():
            add(f"| `{state}` | {_cell(meaning)} | {counts.get(state, 0)} |")
        add("")

    add("## Device and host history")
    add("")
    add(nar["history_intro"])
    add("")
    current = _counts(rows, lambda r: r["dimensions"]["device_host_acceptance"]["current_candidate"])
    add("Current candidate: " + ", ".join(f"`{s}` {n}" for s, n in current) + ".")
    add("")
    history = [(r["id"], h) for r in rows for h in r["dimensions"]["device_host_acceptance"].get("history", [])]
    if history:
        # Date first: the action table owns the lines that start with an ID.
        add("| Date | Build | ID | Commit | Device / host | Verdict | What was observed |")
        add("|---|---|---|---|---|---|---|")
        for id_, h in sorted(history, key=lambda x: (x[1]["build"], x[0])):
            commit = str(h.get("commit") or "not recorded")
            commit = f"`{commit[:9]}`" if len(commit) == 40 else commit
            add(f"| {h['date']} | {h['build']} | {id_} | {commit} | "
                f"{_cell(h['device'])} | `{h['verdict']}` | {_cell(h['observed'])} |")
    else:
        add("No device or host result is recorded for any action.")
    add("")

    add("## Legacy evidence summary")
    add("")
    add(nar["legacy_intro"])
    add("")
    add("| State | Meaning | Rows |")
    add("|---|---|---:|")
    legacy = dict(_counts(rows, lambda r: r["status"]))
    for state, meaning in data["status_semantics"].items():
        add(f"| `{state}` | {_cell(meaning)} | {legacy.get(state, 0)} |")
    add("")

    add("## Source-of-truth and dependency chain")
    add("")
    for line in data["merge_graph"]:
        add(f"- {line}")
    add("")

    add("## Release and CI blockers")
    add("")
    for line in nar["release_blockers"]:
        add(f"- {line}")
    add("")

    add("## Actions by domain")
    add("")
    add(nar["rows_intro"])
    add("")
    for domain, n in _counts(rows, lambda r: r["domain"]):
        add(f"### {domain} ({n})")
        add("")
        add("| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |")
        add("|---|---|---|---|---|---|---|---|---|---|")
        for r in rows:
            if r["domain"] != domain:
                continue
            d = r["dimensions"]
            ref = r["evidence_ref"]
            src = evidence_link(ref, data["provenance_refs"])
            add(f"| {r['id']} | **{_cell(r['feature'])}** — {_cell(r['musician_action'])} | "
                + " | ".join(f"`{d[k]['state']}`" for k, _ in DIMENSIONS)
                + f" | `{r['status']}` | {src} |")
        add("")

    add("## Entry-point pins")
    add("")
    add(nar["pins_intro"])
    add("")
    pins = [(r["id"], r["entry_pin"]) for r in rows if r.get("entry_pin")]
    add("Counts: " + ", ".join(f"{v} {n}" for v, n in sorted(Counter(p["verdict"] for _, p in pins).items())) + ".")
    add("")
    for id_, p in pins:
        rest = f" {p['remaining']}" if p.get("remaining") else ""
        add(f"- {id_} `{p['verdict']}` — {_cell(p['found'])}{_cell(rest) and ' ' + _cell(rest)}")
    add("")

    add("## Independent trace contract and constraints")
    add("")
    for i, line in enumerate(nar["trace_contract"], 1):
        add(f"{i}. {line}")
    add("")
    add(nar["closing"])
    add("")
    return "\n".join(out)


def main(argv: list[str]) -> int:
    data = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    text = render(data)
    if "--write" in argv:
        MD_PATH.write_text(text, encoding="utf-8")
        print(f"wrote {MD_PATH.name}: {len(data['rows'])} actions")
        return 0
    if MD_PATH.read_text(encoding="utf-8") != text:
        print("FEATURE_MATRIX.md differs from its JSON; run feature_matrix_views.py --write", file=sys.stderr)
        return 1
    print("FEATURE_MATRIX.md is the rendering of FEATURE_MATRIX.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
