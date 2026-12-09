#!/usr/bin/env python3
"""Run a fixed external evaluator against two explicit commits. Reports stay on this machine."""
import argparse
from collections import Counter
import hashlib
import io
import json
import math
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile

SUITE = Path(__file__).resolve().parent
FILES = ("Package.swift", "Sources/FrozenEvaluation/Evaluate.swift", "cases-v1.json", "compare.py")
ROLES = ("reference", "candidate")


def command(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def build(revision, folder, jobs):
    # Export just the package parts. Neither revision supplies its own test cases, evaluator,
    # stored score or comparison script. SwiftPM never fetches a remote dependency here.
    paths = ["EchoelStudio/Core/" + part for part in ("Package.swift", "Sources", "Tests")]
    repo = command("git", "rev-parse", "--show-toplevel", cwd=SUITE)
    archive = subprocess.check_output(["git", "archive", revision, *paths], cwd=repo)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(folder, filter="data")
    suite = folder / "EchoelStudio/Core/Evaluation"
    for name in FILES[:2]:
        target = suite / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SUITE / name, target)
    args = ["swift", "build", "--package-path", str(suite), "-j", str(jobs), "-c", "release"]
    subprocess.run(args, check=True, stdout=sys.stderr)
    return Path(command(*args, "--show-bin-path")) / "FrozenEvaluation"


def percentile95(samples):
    return sorted(samples)[math.ceil(0.95 * len(samples)) - 1] if samples else None


def summary(runs, identifiers):
    trials = [trial for run in runs for trial in run["trials"]]
    return {
        "availability": sorted({run["availability"] for run in runs}),
        "manualFallbackWorks": all(run["manualFallbackWorks"] for run in runs),
        "caseCounts": {i: dict(Counter(t["status"] for t in trials if t["id"] == i)) for i in identifiers},
        "latencyP95Milliseconds": percentile95([t["inferenceMilliseconds"] for t in trials if "inferenceMilliseconds" in t]),
    }


def compare(args):
    if not 1 <= args.rounds <= 30 or not 1 <= args.jobs <= 32:
        raise ValueError("rounds must be 1…30; jobs must be 1…32")
    os.umask(0o077)
    args.output.mkdir(mode=0o700, parents=True, exist_ok=False)
    commits = {r: command("git", "rev-parse", "--verify", "--end-of-options",
                         getattr(args, r) + "^{commit}", cwd=SUITE) for r in ROLES}
    fixtures = args.cases.resolve() if args.cases else SUITE / "cases-v1.json"
    sha = hashlib.sha256()
    for name in FILES:
        path = fixtures if name == "cases-v1.json" else SUITE / name
        sha.update(name.encode() + b"\x00" + path.read_bytes() + b"\x00")
    if args.suite_sha256 and args.suite_sha256 != sha.hexdigest():
        raise ValueError("Evaluator or fixtures differ from the supplied independent pin.")
    identifiers = [f["id"] for f in json.loads(fixtures.read_text())]
    if not identifiers or len(identifiers) != len(set(identifiers)):
        raise ValueError("Fixture IDs must be nonempty and unique.")
    metadata = {"os": platform.platform(), "architecture": platform.machine(), "swift": command("swift", "--version"),
                "modelVersion": args.model_version}
    if sys.platform == "darwin":
        metadata.update(hardware=command("sysctl", "-n", "hw.model"), osBuild=command("sw_vers", "-buildVersion"))
    runs = {r: [] for r in ROLES}
    with tempfile.TemporaryDirectory(prefix="echoel-eval-") as temporary:
        binaries = {r: build(commits[r], Path(temporary) / r, args.jobs) for r in ROLES}
        for index in range(args.rounds):
            # Alternate who goes first. Each run uses fresh synthetic projects and sessions.
            for role in (ROLES if index % 2 == 0 else reversed(ROLES)):
                run = json.loads(command(binaries[role], args.mode, fixtures, "1"))
                if [t["id"] for t in run["trials"]] != identifiers:
                    raise ValueError("The execution did not return the frozen case list in order.")
                runs[role].append(run)
                (args.output / f"{role}-{index + 1}.json").write_text(json.dumps(run, indent=2) + "\n")
    result = {r: summary(runs[r], identifiers) for r in ROLES}
    reasons = []
    report = {"suite": "echoelai-v1", "evaluatorSHA256": sha.hexdigest(), "revisions": commits, "mode": args.mode,
              "rounds": args.rounds, "environment": metadata, "scores": result, "reasons": reasons}
    prompts_match = all([(t["id"], t["prompt"]) for t in ref["trials"]] ==
                        [(t["id"], t["prompt"]) for t in cand["trials"]]
                        for ref, cand in zip(runs["reference"], runs["candidate"]))
    if not prompts_match:
        reasons.append("The product versions did not deliver identical synthetic prompts.")
    if any(not result[r]["manualFallbackWorks"] for r in ROLES):
        reasons.append("Manual local fallback failed.")
    for i in identifiers:
        if result["candidate"]["caseCounts"][i].get("passed", 0) != args.rounds:
            reasons.append("Candidate did not pass every trial of " + i)
    if args.mode == "model":
        if not args.suite_sha256:
            reasons.append("Independent evaluator/fixture pin not supplied.")
        if any(result[r]["availability"] != ["available"] for r in ROLES):
            reasons.append("Inference unavailable on at least one revision.")
        if not args.model_version:
            reasons.append("On-device model version not recorded.")
        if args.rounds < 3:
            reasons.append("Fewer than three interleaved rounds.")
        ref, cand = (result[r]["latencyP95Milliseconds"] for r in ROLES)
        if ref is None or cand is None:
            reasons.append("A real inference latency sample is missing.")
        elif cand > ref * 1.25 + 100:
            reasons.append("Candidate p95 exceeds the fixed reference tolerance (25 percent plus 100 ms).")
        if any(t["status"] == "failed" and t["detail"].startswith("Inference error:")
               for rs in runs.values() for run in rs for t in run["trials"]):
            reasons.append("Inference error invalidated the paired comparison.")
    report["passed"] = not reasons
    (args.output / "comparison.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    return 0 if report["passed"] else 2


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", required=True)
    parser.add_argument("--candidate", required=True)
    parser.add_argument("--mode", choices=["replay", "model"], required=True)
    parser.add_argument("--output", type=Path, required=True, help="New directory for local traces and comparison")
    parser.add_argument("--rounds", type=int)
    parser.add_argument("--cases", type=Path, help="Optional separately held synthetic fixtures using the v1 schema")
    parser.add_argument("--suite-sha256", help="Independently approved hash of the fixed grader and fixture file")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--model-version", help="Record the independently known on-device model asset/version")
    options = parser.parse_args()
    if options.rounds is None:
        options.rounds = 3 if options.mode == "model" else 1
    sys.exit(compare(options))
