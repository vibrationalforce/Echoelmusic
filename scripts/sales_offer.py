"""Render independently approved digital products into the website before deployment."""
import argparse
from html import escape
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
PRODUCTS = ("pulse-150", "echoelmusic", "plugins", "echoelai")


def region(page, name, content, indent):
    start, end = f"<!-- {name}:start -->", f"<!-- {name}:end -->"
    if page.count(start) != 1 or page.count(end) != 1 or page.index(start) >= page.index(end):
        raise ValueError(f"Expected one ordered {name} region")
    before, _, tail = page.partition(start)
    return before + start + "\n" + indent + content + end + tail.partition(end)[2]


def approved_link(config):
    if config["state"] == "closed":
        return ""
    if config["state"] != "approved":
        raise ValueError("Unknown sale state")
    for field in ("release_evidence", "fulfilment_evidence", "approval_evidence"):
        if not isinstance(config.get(field), str) or not re.fullmatch(r"[a-f0-9]{40}", config[field]):
            raise ValueError("Missing reviewed evidence for " + field)
    url = urlsplit(config["checkout"])
    stripe = (url.netloc == "buy.stripe.com" and re.fullmatch(r"/[A-Za-z0-9]+", url.path)
              and not url.query)
    gumroad = (re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*\.gumroad\.com", url.netloc)
               and re.fullmatch(r"/l/[A-Za-z0-9_-]+", url.path) and url.query == "wanted=true")
    if url.scheme != "https" or url.fragment or not (stripe or gumroad):
        raise ValueError("Expected a hosted Stripe Payment Link or direct Gumroad checkout")
    for field in ("product", "licence", "price_label"):
        if not isinstance(config.get(field), str) or not config[field].strip():
            raise ValueError("Missing offer detail: " + field)
    return (f'<p>{escape(config["licence"])}</p>\n'
            f'            <a class="button action-link" href="{escape(url.geturl(), quote=True)}">'
            f'Buy {escape(config["product"])} · {escape(config["price_label"])}</a>')


def render(page, config):
    """Continue supporting the previous single-offer home page format."""
    link = approved_link(config)
    block = ""
    if link:
        block = ('<section class="block" aria-labelledby="purchase-title">\n'
                 f'            <h2 id="purchase-title">{escape(config["product"])}</h2>\n            '
                 + link.replace('class="button action-link"', 'class="button action-link" id="buy-product"')
                 + '\n        </section>\n        ')
    return region(page, "direct-sale", block, "        ")


def render_shop(page, offers):
    if set(offers) != set(PRODUCTS):
        raise ValueError("Each digital product needs its own release state")
    used_links = set()
    for product in PRODUCTS:
        config = offers[product]
        link = approved_link(config)
        if link:
            if config["checkout"] in used_links:
                raise ValueError("A checkout must belong to one product")
            used_links.add(config["checkout"])
        content = link or "<p>Paid download coming later.</p>"
        page = region(page, "offer:" + product, content + "\n            ", "            ")
    return page


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--docs", type=Path, default=ROOT / "docs")
    args = parser.parse_args()
    docs = args.docs
    config = json.loads((docs / "sales-offer.json").read_text())
    home, shop, assistant = (docs / n for n in ("index.html", "shop.html", "echoelai/index.html"))
    pages = {}
    if "offers" in config:
        offers = config["offers"]
        pages[shop] = render_shop(shop.read_text(), offers)
        pages[home] = render(home.read_text(), {"state": "closed"})
        state = "approved" if any(item["state"] == "approved" for item in offers.values()) else "closed"
    else:
        pages[home] = render(home.read_text(), config)
        state = config["state"]
    pages[assistant], count = re.subn(r'<body data-offer="(?:approved|closed)">',
                                       f'<body data-offer="{state}">', assistant.read_text())
    if count != 1:
        raise ValueError("Missing EchoelAI offer state")
    for file, html in pages.items():
        if args.write:
            file.write_text(html)
        elif file.read_text() != html:
            raise SystemExit(f"{file.name} differs from the reviewed offer")


if __name__ == "__main__":
    main()
