#!/usr/bin/env python3
"""Read-only, stdlib-only contract check for Studio's public feature handover.

Run from repository root:
  python3 EchoelStudio/Support/CI/check_feature_matrix.py [--paths]
  (--paths: every mapped owner path must exist in this checkout)
  python3 EchoelStudio/Support/CI/test_feature_matrix.py

Does NOT verify real device behavior or private repo permissions. No filesystem writes.
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath

sys.path.insert(0, str(Path(__file__).resolve().parent))
from feature_matrix_views import DIMENSIONS, evidence_link, render  # noqa: E402

STUDIO = Path(__file__).resolve().parents[2]
JSON_PATH = STUDIO / "FEATURE_MATRIX.json"
MD_PATH = STUDIO / "FEATURE_MATRIX.md"
SHA = re.compile(r"^[0-9a-f]{40}$")
ID = re.compile(r"^ST-\d{3}$")
VISIBLE_ID = re.compile(r"^\|\s*(ST-\d{3})\s*\|", re.MULTILINE)
VALID_STATUS = {
    "SOURCE_CANDIDATE", "DRAFT_ONLY", "INDEPENDENT_REFERENCE_CANDIDATE",
    "CI_PASS_CANDIDATE", "PROPOSED", "RESEARCH_ONLY", "MIXED",
    "DEFERRED", "BLOCKED_CI", "RELEASE_VALID_ACCESS_UNKNOWN", "BLOCKED_ACCESS",
}
OWNERSHIP = {"PR569_TREE", "PR574_TREE", "PR575_TREE", "PR601_TREE", "LIVE_TOOLS_TREE", "KNOWLEDGE_TREE", "GENESIS_TREE", "WEBSITE_TREE", "WORKSTATION_HOST_TREE", "UNMAPPED"}


def validate(data: dict, markdown: str, root: Path | None = None) -> list[str]:
    """`root` (the repository root) also checks that every mapped owner path exists there."""
    errors: list[str] = []
    if data.get("schema") != "echoelmusic-studio-feature-evidence-v2":
        errors.append("schema: wrong or missing version")
    if data.get("snapshot_date") != "2026-12-22":
        errors.append("snapshot: must be independently re-dated when this ledger changes")
    refs = data.get("provenance_refs")
    if not isinstance(refs, dict):
        return errors + ["provenance_refs: missing map"]
    for key in ("main", "pr561", "pr563", "pr565", "pr569", "pr574", "pr575", "pr601", "build10101"):
        if not SHA.fullmatch(str(refs.get(key, ""))):
            errors.append(f"provenance_refs.{key}: expected a full 40-digit Git SHA")
    meta = data.get("metadata") or {}
    if meta.get("main_sha") != refs.get("main") or meta.get("integrated_candidate_sha") != refs.get("pr601"):
        errors.append("metadata: main/integrated candidate SHA differs from provenance")
    if "private" not in (meta.get("private_governance_condition") or "").lower():
        errors.append("metadata: explicit private-repo access boundary missing")
    rows = data.get("rows")
    if not isinstance(rows, list) or len(rows) < 120:
        return errors + ["rows: expected at least 120 independently indexed actions"]
    semantics = data.get("dimension_semantics") or {}
    ids: set[str] = set()
    domains: set[str] = set()
    for i, row in enumerate(rows, 1):
        if not isinstance(row, dict):
            errors.append(f"row[{i}]: not an object")
            continue
        id_ = row.get("id")
        if not isinstance(id_, str) or not ID.fullmatch(id_):
            errors.append(f"row[{i}]: invalid stable ID")
            continue
        if id_ in ids:
            errors.append(f"{id_}: duplicate ID")
        ids.add(id_)
        if id_ != f"ST-{i:03d}":
            errors.append(f"{id_}: unexpected index/order, IDs may have drifted")
        for field in ("domain", "feature", "musician_action", "independent_acceptance",
                      "baseline_evidence", "device_status", "open_gap", "trace"):
            if not isinstance(row.get(field), str) or not row[field].strip():
                errors.append(f"{id_}: missing {field}")
        domains.add(str(row.get("domain", "")))
        if row.get("status") not in VALID_STATUS:
            errors.append(f"{id_}: unsupported evidence status")
        ref = row.get("evidence_ref")
        try:
            evidence_link(ref, refs)
        except ValueError as exc:
            errors.append(f"{id_}: {exc}")
        owner = row.get("code_owner")
        owner_status = row.get("ownership_check")
        if not isinstance(owner, str) or not owner:
            errors.append(f"{id_}: code owner must be an explicit path or UNMAPPED_IN_BASELINE")
        elif owner == "UNMAPPED_IN_BASELINE":
            if owner_status != "UNMAPPED" or row.get("ownership_ref") is not None:
                errors.append(f"{id_}: unmapped owner falsely represented as verified")
        else:
            p = PurePosixPath(owner)
            if (owner.startswith("/") or ".." in p.parts
                    or not owner.startswith(("EchoelStudio/", "docs/", "scripts/", "fastlane/"))):
                errors.append(f"{id_}: unsafe or out-of-scope code_owner")
            if owner_status not in OWNERSHIP - {"UNMAPPED"}:
                errors.append(f"{id_}: mapped code_owner lacks exact-tree proof")
            expected = {"PR569_TREE": "pr569", "PR574_TREE": "pr574",
                        "PR575_TREE": "pr575", "PR601_TREE": "pr601",
                        "LIVE_TOOLS_TREE": "pr631LiveTools", "KNOWLEDGE_TREE": "pr631Knowledge", "GENESIS_TREE": "pr631Genesis",
                        "WORKSTATION_HOST_TREE": "pr631WorkstationHost", "WEBSITE_TREE": "pr632Website"}.get(owner_status)
            if row.get("ownership_ref") != expected:
                errors.append(f"{id_}: code_owner tree and source SHA do not match")
        if row.get("device_status") == "DEVICE_VERIFIED" and not row.get("device_evidence"):
            errors.append(f"{id_}: device claim has no independent evidence")
        if row.get("device_status") == "DEVICE_VERIFIED" and (
                (row.get("dimensions") or {}).get("device_host_acceptance") or {}).get("current_candidate") == "NOT_TESTED":
            errors.append(f"{id_}: device claim for a candidate that was never tested on a device")
        if row.get("status") == "BLOCKED_CI" and "fail" not in (
                str(row.get("independent_acceptance")) + str(row.get("open_gap"))).lower() \
                and "unconfirmed" not in str(row.get("independent_acceptance")).lower():
            errors.append(f"{id_}: blocked status lacks a reproducible failing criterion")
        dims = row.get("dimensions") or {}
        if row.get("status") == "DRAFT_ONLY" and (
                (dims.get("implementation") or {}).get("state") == "OWNER_PATH_ON_MAIN"
                or (dims.get("distribution") or {}).get("state") == "OWNER_PATH_IN_UPLOADED_BUILD"):
            errors.append(f"{id_}: a draft-only row cannot have its owner on main or in an uploaded build")
        if row.get("status") == "RELEASED" or row.get("device_status") == "SHIPPED":
            errors.append(f"{id_}: this dated audit has no proof for shipped row status")
        errors.extend(_dimension_errors(id_, row.get("dimensions"), semantics,
                                        (data.get("metadata") or {}).get("newest_valid_build"),
                                        str(data.get("snapshot_date", ""))))
    if len(domains) < 20:
        errors.append("domain coverage unexpectedly shrank")
    for row in rows:
        if root is not None and row.get("ownership_check") != "UNMAPPED" \
                and not (root / str(row.get("code_owner", ""))).exists():
            errors.append(f"{row.get('id')}: owner path missing in this tree: {row.get('code_owner')}")
    if root is not None:
        for row in rows:
            pin = row.get("entry_pin") or {}
            if pin.get("verdict") != "DOOR_ONLY":
                continue
            doors = DOOR.findall(str(pin.get("found", "")))
            if not doors:
                errors.append(f"{row.get('id')}: a found door names no file:line")
            for path, line in doors:
                f = root / "EchoelStudio" / path
                lines = f.read_text(encoding="utf-8").splitlines() if f.is_file() else []
                if not 1 <= int(line) <= len(lines):
                    errors.append(f"{row.get('id')}: door {path}:{line} does not exist in this tree")
                elif not DOOR_MARK.search(lines[int(line) - 1]):
                    errors.append(f"{row.get('id')}: door {path}:{line} carries no label text, "
                                  "accessibility action or keyboard shortcut")
                elif _not_a_door(lines, int(line)):
                    errors.append(f"{row.get('id')}: door {path}:{line} is a page title or a VoiceOver "
                                  "label off any control, not a door the musician can use")
        test_files = {p.stem: p for p in (root / "EchoelStudio").rglob("*Tests.swift")}
        for row in rows:
            tests = (row.get("dimensions") or {}).get("automated_tests") or {}
            if tests.get("state") != "LINUX_CI_PASS_ON_CANDIDATE":
                continue
            for name in tests.get("classes") or []:
                f = test_files.get(name)
                rel = f.relative_to(root).as_posix() if f else ""
                if not rel.startswith(LINUX_PACKAGES) or "/EchoelHostTests/" in rel:
                    errors.append(f"{row.get('id')}: {name} is not a test the Linux CI job runs "
                                  f"({rel or 'no file'}); EchoelHostTests build only on Apple platforms")
        for row in rows:
            history = ((row.get("dimensions") or {}).get("device_host_acceptance") or {}).get("history") or []
            for h in history:
                sha = str(h.get("commit", "")) if isinstance(h, dict) else ""
                if SHA.fullmatch(sha) and not _is_release_commit(root, sha):
                    errors.append(f"{row.get('id')}: device result commit {sha[:9]} is not a commit "
                                  "that changed EchoelStudio/RELEASE in this repository")
    md_ids = VISIBLE_ID.findall(markdown)
    if len(md_ids) != len(rows) or set(md_ids) != ids or len(md_ids) != len(set(md_ids)):
        errors.append("Markdown/JSON mismatch: IDs absent, extra or duplicated")
    if "TestFlight" not in markdown or "private" not in markdown.lower():
        errors.append("public matrix must preserve release and private access caveats")
    if not errors:
        try:
            if render(data) != markdown:
                errors.append("FEATURE_MATRIX.md is not the rendering of the JSON; "
                              "run Support/CI/feature_matrix_views.py --write")
        except (KeyError, TypeError, ValueError) as exc:
            errors.append(f"views cannot be rendered from the JSON: {exc!r}")
    return errors


HISTORY_VERDICTS = {"PASS", "PARTIAL", "FAIL"}
HISTORY_DATE = re.compile(r"(by )?\d{4}-\d{2}-\d{2}")
LAST_VERDICT_STATE = {"PASS": "PASS_EARLIER_BUILD", "PARTIAL": "PARTIAL_EARLIER_BUILD", "FAIL": "FAIL_EARLIER_BUILD"}
DOOR = re.compile(r"((?:App|Core|Engine|DSP|Plugins)/[\w/]+\.swift):(\d+)")
# What makes a source line a door: a quoted title, or a system gesture or key bound to an action.
NOT_A_DOOR = re.compile(r'^\s*\.(navigationTitle|navigationBarTitle)\(')
VOICEOVER_LABEL = re.compile(r'^\s*\.accessibilityLabel\(')
CONTROL = re.compile(r'\b(Button|Toggle|Picker|Menu|Stepper|TextField|SecureField|Slider|Link)\b|'
                     r'\} label: \{|\.(buttonStyle|toggleStyle|onTapGesture|accessibilityAction|keyboardShortcut)\(')


def _not_a_door(lines: list[str], n: int) -> bool:
    """A page title never opens anything; a VoiceOver label is a door only on a control
    (its modifier chain or the control's label closure, read back up to twelve lines)."""
    if NOT_A_DOOR.search(lines[n - 1]):
        return True
    if VOICEOVER_LABEL.search(lines[n - 1]):
        return not any(CONTROL.search(line) for line in lines[max(0, n - 13):n - 1])
    return False


LINUX_PACKAGES = ("EchoelStudio/Core/", "EchoelStudio/DSP/", "EchoelStudio/Engine/")
DOOR_MARK = re.compile(r'"[^"]*[A-Za-z][^"]*"|\.accessibilityAction\(|\.keyboardShortcut\(')


def _is_release_commit(root: Path, sha: str) -> bool:
    """A TestFlight build is cut by changing EchoelStudio/RELEASE; its source commit did that."""
    # A shallow boundary is presented as a root by "git show". Read the stored parent
    # directly: an unavailable parent cannot demonstrate a change to the release marker.
    commit = subprocess.run(["git", "-C", str(root), "cat-file", "-p", sha],
                            capture_output=True, text=True)
    if commit.returncode:
        return False
    parent = next((line[7:] for line in commit.stdout.split("\n\n", 1)[0].splitlines()
                   if line.startswith("parent ")), None)
    if parent is None:
        marker = subprocess.run(["git", "-C", str(root), "cat-file", "-e",
                                 sha + ":EchoelStudio/RELEASE"], capture_output=True)
        return marker.returncode == 0
    diff = subprocess.run(["git", "-C", str(root), "diff", "--name-only", parent, sha,
                           "--", "EchoelStudio/RELEASE"], capture_output=True, text=True)
    return diff.returncode == 0 and "EchoelStudio/RELEASE" in diff.stdout.splitlines()


def _dimension_errors(id_: str, dims: object, semantics: dict, newest: object = None,
                      snapshot: str = "") -> list[str]:
    """Six dimensions, each in a declared state; device results name their build."""
    if not isinstance(dims, dict):
        return [f"{id_}: dimensions missing"]
    errors: list[str] = []
    for key, _ in DIMENSIONS:
        state = (dims.get(key) or {}).get("state")
        if state not in (semantics.get(key) or {}):
            errors.append(f"{id_}: {key} state {state!r} is not declared in dimension_semantics")
    device = dims.get("device_host_acceptance") or {}
    if device.get("current_candidate") != "NOT_TESTED":
        errors.append(f"{id_}: no device result exists for the current candidate; current_candidate must stay NOT_TESTED")
    history = device.get("history")
    if not isinstance(history, list):
        errors.append(f"{id_}: device history must be a list")
        history = []
    for h in history:
        ok = (isinstance(h, dict) and type(h.get("build")) is int and h["build"] >= 10000
              and h.get("verdict") in HISTORY_VERDICTS and HISTORY_DATE.fullmatch(str(h.get("date", "")))
              and h.get("device") and h.get("observed"))
        if not ok:
            errors.append(f"{id_}: a device result needs a date (YYYY-MM-DD or 'by YYYY-MM-DD'), an integer "
                          "TestFlight build, device, observed and PASS/PARTIAL/FAIL")
        elif not (SHA.fullmatch(str(h.get("commit", ""))) or h.get("commit") == "UNMEASURED"):
            errors.append(f"{id_}: a device result names its source commit as a full SHA or UNMEASURED")
        elif type(newest) is not int or h["build"] > newest:
            errors.append(f"{id_}: build {h['build']} is newer than the newest VALID build {newest!r}")
        elif snapshot and str(h["date"]).removeprefix("by ") > snapshot:
            errors.append(f"{id_}: a device result dated {h['date']} lies after the snapshot {snapshot}")
    builds = [h["build"] for h in history if isinstance(h, dict) and type(h.get("build")) is int]
    if builds != sorted(builds):
        errors.append(f"{id_}: device results are not in build order, so the last one is not the newest")
    if history and isinstance(history[-1], dict):
        expected = LAST_VERDICT_STATE.get(history[-1].get("verdict"))
        if expected and device.get("state") != expected:
            errors.append(f"{id_}: device state {device.get('state')!r} does not follow the last result "
                          f"({history[-1].get('verdict')} needs {expected})")
    if history and device.get("state") == "NEVER_TESTED_ON_RECORD":
        errors.append(f"{id_}: recorded device result contradicts NEVER_TESTED_ON_RECORD")
    if not history and device.get("state") != "NEVER_TESTED_ON_RECORD":
        errors.append(f"{id_}: device state claims a result that has no history entry")
    dist = dims.get("distribution") or {}
    if dist.get("state") in {"OWNER_PATH_IN_UPLOADED_BUILD", "TESTFLIGHT_GROUP_OFFER", "FIX_NOT_IN_BUILD"} and not str(dist.get("build", "")).isdigit():
        errors.append(f"{id_}: distribution names no build")
    return errors


def main() -> int:
    try:
        data = json.loads(JSON_PATH.read_text(encoding="utf-8"))
        md = MD_PATH.read_text(encoding="utf-8")
    except (OSError, ValueError) as exc:
        print(f"Matrix could not be read: {exc}", file=sys.stderr)
        return 2
    root = STUDIO.parent if "--paths" in sys.argv[1:] else None
    errors = validate(data, md, root)
    if errors:
        print("\n".join(f"FAIL: {error}" for error in errors), file=sys.stderr)
        return 1
    print(f"OK: {len(data['rows'])} Studio feature actions, "
          f"{len(set(row['domain'] for row in data['rows']))} domains; "
          "owner paths declared, release/privacy boundaries intact. "
          "This does not prove runtime or device completion.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
