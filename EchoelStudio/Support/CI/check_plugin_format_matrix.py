#!/usr/bin/env python3
"""Read-only check and deterministic view for the plug-in target crosswalk.

Run from repository root:
  python3 EchoelStudio/Support/CI/check_plugin_format_matrix.py
  python3 EchoelStudio/Support/CI/check_plugin_format_matrix.py --write
This is an inventory/coverage gate, not a DSP, host or release test.
"""
import argparse
import hashlib
import json
import plistlib
import sys
from pathlib import Path

STUDIO = Path(__file__).resolve().parents[2]

def blob(path):
    raw = path.read_bytes()
    return hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest()

def cell(value):
    return str(value).replace("|", "\\|").replace("\n", " ").strip()

def render(d, ledger):
    out = ["# Echoelmusic — Plug-in & format target matrix", "",
           "<!-- Generated from PLUGIN_FORMAT_MATRIX.json and FEATURE_MATRIX.json. Do not edit by hand. -->", "",
           f"Audit: {d['audit_date']}. Combined source before ledger refresh: `{d['source']['commit']}`. Feature snapshot: {d['source']['feature_snapshot']}.", "",
           d["note"], "",
           f"**Coverage:** {len(ledger['rows'])} existing actions in {len({r['domain'] for r in ledger['rows']})} domains; {sum(p['role']=='instrument' for p in d['products'])} instruments, {sum(p['role']=='effect' for p in d['products'])} effects and one legacy AU identity. All actions mapped exactly once to a primary target family.", "",
           "The [feature matrix](FEATURE_MATRIX.md) records the evidence for each action. Format targets remain subject to independent host testing.", "",
           "## Formats", "", "| Format | Platform | Priority | Contract |", "|---|---|---|---|"]
    for f in d["formats"]:
        out.append(f"| [{cell(f['id'])}]({f['url']}) | {cell(f['platforms'])} | {f['priority']} | {cell(f['contract'])} |")
    out += ["", "## Registered AU identities", "", "| Product | Manufacturer / type / subtype | Role | Target formats (not delivery) |", "|---|---|---|---|"]
    for p in d["products"]:
        out.append(f"| {cell(p['name'])} | `{p['manufacturer']}/{p['type']}/{p['subtype']}` | {p['role']} | {', '.join(p['target_formats'])} |")
    out += ["", "## Proposed modules", "", "Working labels; no new component identities allocated.", "",
            "| ID | Module | Role | Scope |", "|---|---|---|---|"]
    for p in d["proposed"]:
        out.append(f"| {p['id']} | {cell(p['name'])} | {cell(p['role'])} | {cell(p['scope'])} |")
    out += ["", "## All existing feature actions mapped to a primary target", "",
            "Additional adapters may share an action, but the primary family is unique. Host support and OS permissions can narrow a proposed plug-in scope.", ""]
    by_id = {r["id"]: r for r in ledger["rows"]}
    for f in d["families"]:
        out += [f"### {f['title']} ({len(f['actions'])})", "", f"Priority: {f['priority']}. {f['scope']}", "",
                f"Target: {f['target']}", "", "| ID | Feature | Evidence label |", "|---|---|---|"]
        for id_ in f["actions"]:
            row = by_id[id_]
            out.append(f"| {id_} | {cell(row['feature'])} | `{row['status']}` |")
        out.append("")
    out += ["## Acceptance gates", ""] + [f"- {x}" for x in d["acceptance"]] + [""]
    return "\n".join(out)

def validate(d, ledger, components):
    errors = []
    if (d["source"]["feature_snapshot"] != ledger["snapshot_date"]
            or d["source"]["commit"] != ledger["provenance_refs"]["releaseIntegration"]):
        errors.append("feature snapshot or combined source revision mismatch")
    ids = [r["id"] for r in ledger["rows"]]
    assigned = [a for f in d["families"] for a in f["actions"]]
    if len(assigned) != len(ids) or set(assigned) != set(ids) or len(set(assigned)) != len(assigned):
        errors.append("missing, extra or duplicate feature mapping")
    key = lambda p: (p["manufacturer"], p["type"], p["subtype"], p["name"])
    actual = [key(p) for p in components]
    declared = [key(p) for p in d["products"]]
    # Display names are editable. A renamed duplicate still conflicts in a host.
    if actual != declared or len({identity[:3] for identity in actual}) != len(actual):
        errors.append("AudioComponents registry mismatch")
    if len({f["id"] for f in d["formats"]}) != len(d["formats"]):
        errors.append("duplicate format")
    formats = {f["id"] for f in d["formats"] if f["priority"] != "EXCLUDED"}
    for p in d["products"]:
        targets = p["target_formats"]
        if (p["source_state"] != "REGISTERED_SOURCE" or "AUv3" not in targets
                or len(targets) != len(set(targets)) or not set(targets) <= formats):
            errors.append("invalid source or format claim")
        expected_role = "legacy_alias" if p["subtype"] == "echl" else {"aumu":"instrument","aufx":"effect"}.get(p["type"])
        if expected_role is None or p["role"] != expected_role:
            errors.append("incorrect AU role")
    family_ids = [f["id"] for f in d["families"]]
    if len(set(family_ids)) != len(family_ids):
        errors.append("duplicate family")
    proposal_ids = [p["id"] for p in d["proposed"]]
    if len(set(proposal_ids)) != len(proposal_ids):
        errors.append("duplicate proposed module")
    if any(p["family"] not in family_ids or p["status"] != "PROPOSED" or p["identity"] != "UNASSIGNED" for p in d["proposed"]):
        errors.append("unproven proposed identity or invalid family")
    return errors

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--built-plist", type=Path, help="Also compare every identity in the built extension")
    args = parser.parse_args()
    matrix = STUDIO / "FEATURE_MATRIX.json"
    plist = STUDIO / "Plugins/AUv3/Info.plist"
    d = json.loads((STUDIO / "PLUGIN_FORMAT_MATRIX.json").read_text(encoding="utf-8"))
    ledger = json.loads(matrix.read_text(encoding="utf-8"))
    components = plistlib.loads(plist.read_bytes())["NSExtension"]["NSExtensionAttributes"]["AudioComponents"]
    errors = validate(d, ledger, components)
    if args.built_plist:
        built = plistlib.loads(args.built_plist.read_bytes())["NSExtension"]["NSExtensionAttributes"]["AudioComponents"]
        errors.extend("built extension: " + error for error in validate(d, ledger, built))
    if blob(matrix) != d["source"]["feature_matrix_blob"] or blob(plist) != d["source"]["auv3_plist_blob"]:
        errors.append("source blob changed: re-audit the feature crosswalk and AU registry before promotion")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    view = STUDIO / "PLUGIN_FORMAT_MATRIX.md"
    generated = render(d, ledger)
    if args.write:
        view.write_text(generated, encoding="utf-8")
    elif view.read_text(encoding="utf-8") != generated:
        print("target matrix view drift; run with --write", file=sys.stderr)
        return 1
    print(f"OK: {len(ledger['rows'])} actions mapped, {len(components)} AU identities, {len(d['proposed'])} proposed modules")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
