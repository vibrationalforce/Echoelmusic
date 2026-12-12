"""Offline publication checks for visitor pages. Browser journeys run separately."""
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[2] / "docs"


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = Counter()
        self.urls = []
        self.menu = []
        self.legal = []
        self.current = None
        self.feed(path.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, raw):
        attrs = dict(raw)
        if "id" in attrs:
            self.ids[attrs["id"]] += 1
        if tag == "nav":
            self.current = {"Main": self.menu, "Site": self.legal}.get(attrs.get("aria-label"))
        if tag == "a" and self.current is not None:
            self.current.append(attrs.get("href", "").lstrip("/"))
        for key in ("href", "src"):
            if key in attrs:
                self.urls.append(attrs[key])

    def handle_endtag(self, tag):
        if tag == "nav":
            self.current = None


def check():
    pages = {f.name: Page(f) for f in ROOT.glob("*.html") if f.name != "og-image.html"}
    errors = []
    for name, page in pages.items():
        if page.menu != ["features.html", "shop.html", "artist.html", "support.html"]:
            errors.append(f"{name} has a different primary menu")
        if page.legal != ["privacy.html", "terms.html", "impressum.html", "accessibility.html"]:
            errors.append(f"{name} has a different legal footer")
        if "navToggle" in page.ids or "menuOverlay" in page.ids:
            errors.append(f"{name} contains the superseded overlay")
        for key, count in page.ids.items():
            if count > 1:
                errors.append(f"{name} has {count} elements with ID {key}")
        for href in page.urls:
            url = urlsplit(href)
            if url.scheme or url.netloc:
                continue
            target = unquote(url.path).lstrip("/") or ("index.html" if url.path else name)
            dest = (ROOT / target).resolve()
            if dest.is_dir():
                dest /= "index.html"
            if not dest.is_relative_to(ROOT) or not dest.is_file():
                errors.append(f"{name} has missing local target {href}")
            elif url.fragment and target in pages and unquote(url.fragment) not in pages[target].ids:
                errors.append(f"{name} has missing anchor {href}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"{len(pages)} visitor pages share the menu and legal links. Local targets resolve.")


if __name__ == "__main__":
    check()
