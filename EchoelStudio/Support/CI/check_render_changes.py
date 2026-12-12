"""Flag new render-path findings, even when other findings disappear."""
from collections import Counter
import json
from pathlib import Path
from render_hazards import tree_census

BASE = Path(__file__).with_name("render_baseline.json")


def fingerprint(hit):
    # Moving a function in a file should not change the result.
    return (hit["file"], hit["class"], hit["function"], hit["text"].strip())


def additions(current, baseline):
    return Counter(map(fingerprint, current)) - Counter(map(tuple, baseline))


def main():
    hits, functions, files = tree_census()
    if not files or not functions:
        raise SystemExit("Empty render census")
    baseline = json.loads(BASE.read_text())
    new = additions(hits, baseline["findings"])
    print(f"Static render scan of {functions} functions in {files} files found {len(hits)} matching lines.")
    for (file, kind, function, text), count in new.items():
        print(f"{file} {function} [{kind}] x{count}: {text}")
    if new:
        raise SystemExit("Review additional render findings against the reference before promotion.")


if __name__ == "__main__":
    main()
