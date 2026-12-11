"""Build an owner-only offline edition. Never use its output as a website or app resource."""
import argparse
import base64
import hashlib
from html import escape
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

from build import write_outputs

SLUG = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,99}\Z")
SHA = re.compile(r"[0-9a-f]{40}\Z")
DIGEST = re.compile(r"[0-9a-f]{64}\Z")
EXPORT = "echoelai/export.json"


def sources(register):
    rows = {}
    for row in register["repositories"]:
        name = row["repo"]
        if not SLUG.fullmatch(name) or name in rows or not SHA.fullmatch(row["sha"]):
            raise ValueError("Invalid repository identity")
        if row["visibility"] not in ("private", "public"):
            raise ValueError("Unknown visibility")
        if row.get("approved_sha256") is not None and not DIGEST.fullmatch(row["approved_sha256"]):
            raise ValueError("Invalid approved export digest")
        rows[name] = row
    if not rows:
        raise ValueError("A register must name at least one source")
    return rows


def reviewed_cards(row, checkouts):
    if not row.get("approved_sha256"):
        return []
    checkout = (checkouts / row["repo"]).resolve()
    if checkout.parent != checkouts.resolve():
        raise ValueError("Unexpected local checkout")
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0", GIT_ALLOW_PROTOCOL="")
    ref = row["sha"] + ":" + EXPORT
    # A small offline cache can replace a full local checkout. The operator pins the same
    # SHA-256 after retrieving the file by commit from the source repository.
    cached = checkout / row["sha"] / "export.json"
    if cached.is_file():
        if cached.resolve() != cached or cached.stat().st_size > 65536:
            raise ValueError("Invalid cached evidence")
        raw = cached.read_bytes()
    else:
        size = int(subprocess.check_output(["git", "-C", checkout, "cat-file", "-s", ref], env=env))
        if size > 65536:
            raise ValueError("Export exceeds review limit")
        raw = subprocess.check_output(["git", "-C", checkout, "cat-file", "blob", ref], env=env)
    if hashlib.sha256(raw).hexdigest() != row["approved_sha256"]:
        raise ValueError("Export differs from the reviewed bytes")
    data = json.loads(raw)
    if data.get("schema") != "echoelai-owner-cards/v1" or set(data) != {"schema","cards"}:
        raise ValueError("Unknown export schema")
    cards = data["cards"]
    if not isinstance(cards,list) or not 1 <= len(cards) <= 24:
        raise ValueError("Invalid card count")
    for card in cards:
        if not isinstance(card,dict) or set(card) != {"title","finding"}:
            raise ValueError("Knowledge cards accept plain text only")
        for key, limit in (("title",100),("finding",600)):
            if not isinstance(card[key],str) or not 1 <= len(card[key].strip()) <= limit:
                raise ValueError("Invalid knowledge text")
    return cards


def review(register, previous, checkouts):
    current, old = sources(register), sources(previous)
    if not old.keys() <= current.keys():
        raise ValueError("Repository removed from the candidate")
    panels = []
    searchable = []
    changes = []
    for name,row in current.items():
        before = old.get(name)
        if before and before.get("approved_sha256") and not row.get("approved_sha256"):
            raise ValueError("Reviewed coverage lost: "+name)
        cards = reviewed_cards(row,checkouts)
        if row != before:
            changes.append(name)
        url = f'https://github.com/vibrationalforce/{name}/tree/{row["sha"]}'
        for card in cards:
            searchable.append({"title":[card["title"]]*2,"summary":[card["finding"]]*2,
                               "source":f'https://github.com/vibrationalforce/{name}/blob/{row["sha"]}/{EXPORT}'})
        view = ''.join('<dt>'+escape(c["title"])+'</dt><dd>'+escape(c["finding"])+'</dd>' for c in cards)
        status = 'Freigegebene Wissenskarten: '+str(len(cards)) if cards else 'Nur Revisionsstand'
        panels.append(f'<li><a href="{url}" rel="noreferrer">{escape(name)}</a> · {status} · <code>{row["sha"][:8]}</code><dl>{view}</dl></li>')
    return panels, changes, searchable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--register", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--checkouts", type=Path, required=True)
    parser.add_argument("--owner-file", type=Path, required=True)
    args = parser.parse_args()
    output = args.owner_file.resolve()
    if output.suffix != ".html" or output.is_relative_to(Path(__file__).resolve().parents[3]):
        parser.error("Choose a private HTML output location outside the product checkout")
    register = json.loads(args.register.read_text())
    panels, changes, searchable = review(register,json.loads(args.baseline.read_text()),args.checkouts)
    with tempfile.TemporaryDirectory() as work:
        file = Path(work)/"base.html"
        write_outputs(portable=file)
        html = file.read_text()
    marker = '<p id="status" role="status">'
    if html.count(marker) != 1:
        raise ValueError("Assistant entry changed; inspect it before building")
    encoded = base64.b64encode(json.dumps(register,ensure_ascii=False,indent=2).encode()).decode('ascii')
    box = ('<details><summary>Privates Atelier · Repo-Stand</summary>'
           '<p>Diese Datei ist nur für dich. Die Kundenversion enthält das öffentliche Produktwissen.</p>'
           '<ul>'+''.join(panels)+'</ul>'
           f'<a download="EchoelAI-Register.json" href="data:application/json;base64,{encoded}">Privates Quellenregister speichern</a></details>')
    empty = '<script id="owner-knowledge" type="application/json">[]</script>'
    if html.count(empty) != 1:
        raise ValueError("Missing or previously populated owner catalog")
    safe = json.dumps(searchable, ensure_ascii=False).replace("<", "\\u003c")
    html = html.replace(empty, empty.replace("[]",safe))
    output.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w",dir=output.parent,delete=False) as pending:
        pending.write(html.replace(marker,box+marker))
    Path(pending.name).replace(output)
    print(f"{len(panels)} repositories checked; changed since baseline: {', '.join(changes) or 'none'}")


if __name__ == "__main__":
    main()
