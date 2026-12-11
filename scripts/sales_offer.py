"""Render the optional direct-sale offer into the public home page before deployment."""
import argparse
from html import escape
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
START = "<!-- direct-sale:start -->"
END = "<!-- direct-sale:end -->"


def render(page, config):
    if page.count(START) != 1 or page.count(END) != 1:
        raise ValueError("Expected one direct-sale region")
    mode = config["state"]
    block = ""
    if mode == "approved":
        for field in ("release_evidence", "fulfilment_evidence", "approval_evidence"):
            if not isinstance(config.get(field), str) or not re.fullmatch(r"[a-f0-9]{40}", config[field]):
                raise ValueError("Missing reviewed evidence for " + field)
        url = urlsplit(config["checkout"])
        if (url.scheme != "https" or url.netloc != "buy.stripe.com"
                or not re.fullmatch(r"/[A-Za-z0-9]+", url.path) or url.query or url.fragment):
            raise ValueError("Expected a live Stripe hosted Payment Link")
        for field in ("product", "licence", "price_label"):
            if not isinstance(config.get(field), str) or not config[field].strip():
                raise ValueError("Missing offer detail: " + field)
        block = (
            '<section class="block" aria-labelledby="purchase-title">\n'
            f'            <h2 id="purchase-title">{escape(config["product"])}</h2>\n'
            f'            <p>{escape(config["licence"])}</p>\n'
            f'            <a class="button action-link" id="buy-product" href="{escape(url.geturl(), quote=True)}">'
            f'Buy {escape(config["product"])} · {escape(config["price_label"])}</a>\n        </section>\n        '
        )
    elif mode != "closed":
        raise ValueError("Unknown sale state")
    prefix, _, tail = page.partition(START)
    _, marker, suffix = tail.partition(END)
    if not marker: raise ValueError("Direct-sale markers out of order")
    return prefix + START + "\n        " + block + END + suffix


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--docs", type=Path, default=ROOT / "docs")
    args = parser.parse_args()
    file = args.docs / "index.html"
    original = file.read_text()
    config = json.loads((args.docs / "sales-offer.json").read_text())
    result = render(original, config)
    assistant = args.docs / "echoelai/index.html"
    initial_assistant = assistant.read_text()
    current_assistant, count = re.subn(r'<body data-offer="(?:approved|closed)">',
                                       f'<body data-offer="{config["state"]}">', initial_assistant)
    if count != 1:
        raise ValueError("Missing EchoelAI offer state")
    if args.write:
        file.write_text(result)
        assistant.write_text(current_assistant)
    elif original != result or initial_assistant != current_assistant:
        raise SystemExit("Direct-sale HTML differs from the reviewed offer")



if __name__ == "__main__":
    main()
