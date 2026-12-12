"""Compile reviewed public source cards without network, model access or repository execution."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
START = '<script id="repo-knowledge" type="application/json">'
END = '</script>'
PUBLIC_REPO = "vibrationalforce/Echoelmusic"


def compile_cards(manifest, root):
    available = []
    identifiers = set()
    for item in manifest:
        if item["repo"] != PUBLIC_REPO or not re.fullmatch(r"[a-f0-9]{40}", item["revision"]):
            raise ValueError("Unreviewed source repository or revision")
        if item["id"] in identifiers:
            raise ValueError("Duplicate knowledge card")
        identifiers.add(item["id"])
        path = (root / item["path"]).resolve()
        if not path.is_relative_to(root.resolve()) or item["path"].startswith("/") or ".." in Path(item["path"]).parts:
            raise ValueError("Invalid source path")
        raw = path.read_bytes()
        if hashlib.sha256(raw).hexdigest() != item["sha256"]:
            raise ValueError("Source changed; review its meaning and its revision: " + item["path"])
        lines = raw.decode("utf-8").splitlines()
        hits = [n for n, line in enumerate(lines, 1) if item["anchor"] in line]
        if len(hits) != 1 or any(len(item[field]) != 2 for field in ("title", "summary")):
            raise ValueError("Ambiguous source or incomplete translation")
        url = f'https://github.com/{PUBLIC_REPO}/blob/{item["revision"]}/{item["path"]}#L{hits[0]}'
        available.append(dict(id=item["id"], title=item["title"], summary=item["summary"], source=url))
    return available


def render(template, cards):
    if template.count(START) != 1:
        raise ValueError("Expected one knowledge catalog")
    before, _, rest = template.partition(START)
    _, end, after = rest.partition(END)
    if not end:
        raise ValueError("Unclosed knowledge catalog")
    content = json.dumps(cards, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
    return before + START + content + END + after


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--verify-git", action="store_true", help="Require every cited revision in the local Git object database")
    args = parser.parse_args()
    file = HERE / "EchoelAssistant.html"
    original = file.read_text()
    manifest = json.loads((HERE / "knowledge.json").read_text())
    verified = compile_cards(manifest, ROOT)
    if args.verify_git:
        for item in manifest:
            ref = item["revision"] + ":" + item["path"]
            data = subprocess.check_output(["git", "-C", ROOT, "cat-file", "blob", ref])
            if hashlib.sha256(data).hexdigest() != item["sha256"]:
                raise ValueError("Pinned revision and reviewed source differ")
    current = render(original, verified)
    if args.write:
        file.write_text(current)
    elif current != original:
        raise SystemExit("Assistant differs from reviewed sources")
    print(f"{len(verified)} pinned public knowledge cards verified")


if __name__ == "__main__":
    main()
