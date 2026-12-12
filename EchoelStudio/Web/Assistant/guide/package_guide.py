"""Insert the optional local source guide into the portable browser edition."""
import json
from .sources import answer_cards, GUIDE


def include_guide(template):
    model = json.loads((GUIDE / "weights.json").read_text())
    cards = answer_cards()
    if model["schema"] != 1 or set(model["labels"]) != {card["id"] for card in cards} | {"clarify"}:
        raise ValueError("Offline guide and its answer catalog do not match")
    payload = json.dumps({"model": model, "cards": cards}, ensure_ascii=True, separators=(",", ":"))
    data = '<script id="guide-model" type="application/json">' + payload.replace("<", r"\u003c") + '</script>'
    script = (GUIDE / "predict.js").read_text() + "\n" + (GUIDE / "panel.js").read_text()
    if template.count("</body>") != 1:
        raise ValueError("Offline guide insertion point changed")
    panel = (GUIDE / "panel.html").read_text()
    return template.replace("</body>", panel + data + "<script>" + script + "</script></body>")
