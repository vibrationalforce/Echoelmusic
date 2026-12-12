"""Render independently approved digital products into the website before deployment."""
import argparse
from html import escape
import json
from pathlib import Path
import re
import storefront

ROOT = Path(__file__).resolve().parents[1]
PRODUCTS = ("echoelmusic", "plugins", "echoelai")


def region(page, name, content, indent):
    start, end = f"<!-- {name}:start -->", f"<!-- {name}:end -->"
    if page.count(start) != 1 or page.count(end) != 1 or page.index(start) >= page.index(end):
        raise ValueError(f"Expected one ordered {name} region")
    before, _, tail = page.partition(start)
    return before + start + "\n" + indent + content + end + tail.partition(end)[2]


def approved_link(config):
    if config == {"state": "closed"}:
        return ""
    if config.get("state") != "approved":
        raise ValueError("Invalid catalogue state")
    url, label, details = storefront.offer(config)
    return (f'<p>{details}</p>\n'
            f'            <a class="button action-link" href="{escape(url)}">{escape(label)}</a>')


def render(page, config):
    return storefront.render(page, {"state": "invitation"} if config == {"state": "closed"} else config)


# Build the official URL from an approved product identifier. No redirects,
# checkout parameters or test endpoints come from user input or the device.
PLATFORMS = {
    'android': ('Google Play', r'[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+',
                'https://play.google.com/store/apps/details?id='),
    'windows': ('Microsoft Store', r'[A-Z0-9]{12}', 'https://apps.microsoft.com/detail/'),
    'linux': ('Flathub', r'[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z][a-zA-Z0-9_]*){2,}',
              'https://flathub.org/apps/'),
    'macos': ('Mac App Store', r'[1-9][0-9]{6,11}', 'https://apps.apple.com/app/id'),
}

def platform_links(platforms):
    if set(platforms) != set(PLATFORMS):
        raise ValueError('Missing or unknown platform')
    links = []
    for key, (title, pattern, prefix) in PLATFORMS.items():
        row = platforms[key]
        if row == {'state':'closed'}:
            continue
        required = ('release_evidence', 'fulfilment_evidence', 'approval_evidence')
        if set(row) != {'state', 'listing_id', *required} or row['state'] != 'approved':
            raise ValueError('Unreviewed listing for ' + key)
        if any(not re.fullmatch('[a-f0-9]{40}', row[field]) for field in required):
            raise ValueError('Missing evidence for ' + key)
        if not re.fullmatch(pattern, row['listing_id']):
            raise ValueError('Invalid product identifier for ' + key)
        links.append(f'<a href="{prefix}{row["listing_id"]}">{title}</a>')
    return '\n        '.join(links)

def render_shop(page, offers, platforms=None):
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
        page = region(page, "offer:" + product, (link + "\n            ") if link else "", "            ")
    if platforms is None:
        platforms = {k:{'state':'closed'} for k in PLATFORMS}
    listings = platform_links(platforms)
    page = region(page, "platforms", listings + ("\n        " if listings else ""), "        ")
    message = "" if used_links or listings else "Purchases are currently unavailable."
    page = region(page, "availability", message + "\n        ", "        ")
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
        pages[shop] = render_shop(shop.read_text(), offers, config["platforms"])
        hero = json.loads(storefront.CONFIG.read_text())
        if hero["state"] == "approved" and hero not in offers.values():
            raise ValueError("Hero must match one reviewed catalogue entry")
        pages[home] = storefront.render(home.read_text(), hero)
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
