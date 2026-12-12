"""Resolve every answer against the checked-in, hash-pinned public sources."""
import json
from pathlib import Path
import sys

GUIDE = Path(__file__).resolve().parent
sys.path.insert(0, str(GUIDE.parent))
from knowledge import compile_cards, ROOT


def answer_cards():
    manifest = json.loads((GUIDE.parent / "knowledge.json").read_text())
    law = next(row for row in manifest if row["id"] == "principles")
    fields = ("repo", "revision", "path", "sha256")
    for section in json.loads((GUIDE / "policy.json").read_text()):
        manifest.append({**{field: law[field] for field in fields}, **section})
    return compile_cards(manifest, ROOT)
