"""Generate the website routes or a single portable EchoelAI file from the app resources."""
import argparse
import base64
import json
from pathlib import Path
import tempfile
import sys

WEB = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(WEB))
from standalone import bundle
from guide.package_guide import include_guide
from knowledge import compile_cards, render, ROOT, HERE


def write_outputs(docs=None, portable=None, model_server=False):
    template = (WEB / "Assistant/EchoelAssistant.html").read_text()
    cards = compile_cards(json.loads((HERE / "knowledge.json").read_text()), ROOT)
    if template != render(template, cards):
        raise ValueError("Rebuild the reviewed knowledge catalog before packaging")
    template = include_guide(template)
    rehearsal = (WEB / "CreatorRehearsal.html").read_bytes()
    monitor = (WEB / "StreamMonitor.html").read_bytes()
    with tempfile.TemporaryDirectory() as work:
        studio = Path(work) / "studio.html"
        bundle(studio)
        mixer = studio.read_bytes()
    if docs:
        target = docs / "echoelai"
        target.mkdir(parents=True, exist_ok=True)
        (target / "index.html").write_text(template)
        (target / "studio.html").write_bytes(mixer)
        (target / "rehearsal.html").write_bytes(rehearsal)
        (docs / "live").mkdir(exist_ok=True)
        (docs / "live/index.html").write_bytes(monitor)
    if portable:
        assets = {"mixer": mixer, "rehearsal": rehearsal, "monitor": monitor}
        encoded = {name: base64.b64encode(data).decode("ascii") for name, data in assets.items()}
        marker = '<script id="pack" type="application/json">{}</script>'
        assert template.count(marker) == 1
        if model_server:
            template = template.replace("default-src 'none';", "default-src 'none'; connect-src 'self';", 1)
            template = template.replace("</body>", (HERE / "model-chat.html").read_text() + "</body>", 1)
        portable.write_text(template.replace(marker, marker.replace("{}", json.dumps(encoded))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--docs", type=Path)
    parser.add_argument("--portable", type=Path)
    parser.add_argument("--model-server", action="store_true", help="Enable same-origin language model requests in the portable file")
    args = parser.parse_args()
    if args.model_server and not args.portable:
        parser.error("--model-server requires --portable")
    if not (args.docs or args.portable):
        parser.error("Choose --docs or --portable")
    write_outputs(args.docs, args.portable, args.model_server)
