"""Offline route checks for the GitHub Pages files, independent of the generator.

Run python3 -B -m unittest discover -s scripts/tests -p 'test_site_redirects.py' -v
This models directory indexes and the three possible extensionless HTML matches.
An actual host's response codes and browser navigation require separate checks.
"""
from html.parser import HTMLParser
from pathlib import Path
import re
import unittest
from xml.etree import ElementTree as ET


DOCS = Path(__file__).resolve().parents[2] / "docs"
ORIGIN = "https://echoelmusic.com"
DIRECT = {"/privacy", "/terms", "/support"}
# Keep the expected public destinations independent of scripts/site_redirects.py.
ALIASES = {
    **{"/" + code: "/" for code in "ar de es fr hi it ja ko pt ru zh".split()},
    **{path: path + ".html" for path in DIRECT},
    "/app": "/", "/download": "/", "/beratung": "/", "/consulting.html": "/",
    "/datenschutz": "/privacy.html", "/agb": "/terms.html", "/hilfe": "/support.html",
    "/barrierefreiheit": "/accessibility.html", "/gesundheit": "/health.html",
    "/sicherheit": "/security.html",
}


class Page(HTMLParser):
    def __init__(self, source):
        super().__init__()
        self.canonicals, self.refreshes, self.links = [], [], []
        self.noindex = self.script = self.base = False
        self.feed(source)
        self.close()

    def handle_starttag(self, tag, attrs):
        values = {k: v or "" for k, v in attrs}
        if tag == "link" and "canonical" in values.get("rel", "").lower().split():
            url = values.get("href", "")
            self.canonicals.append(url + "/" if url == ORIGIN else url)
        if tag == "meta":
            content = values.get("content", "")
            if values.get("http-equiv", "").lower() == "refresh":
                self.refreshes.append(content)
            if values.get("name", "").lower() in {"robots", "googlebot"}:
                self.noindex |= bool(re.search(r"\b(noindex|none)\b", content, re.I))
        if tag == "a":
            self.links.append(values.get("href"))
        self.script |= tag == "script"
        self.base |= tag == "base"


def file_key(path):
    return path + "index.html" if path.endswith("/") else path


def resolve(files, path, *, prefer_html=False):
    """Model the two possible lookup orders for /name next to /name.html."""
    key = file_key(path)
    if key in files:
        return key
    if prefer_html and path + ".html" in files:
        return path + ".html"
    if path + "/index.html" in files:
        return path + "/index.html"
    return None


class SiteRedirectTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = {
            "/" + p.relative_to(DOCS).as_posix(): Page(p.read_text(encoding="utf-8"))
            for p in DOCS.rglob("*.html")
            if p.relative_to(DOCS).parts[0] not in {"dev", "adr", "research"}
        }
        cls.sitemap = (DOCS / "sitemap.xml").read_text(encoding="utf-8")

    def check_destination(self, page, target):
        self.assertEqual(page.canonicals, [ORIGIN + target], target)
        self.assertFalse(page.noindex or page.refreshes or page.base, target)

    def check_sitemap(self, xml):
        urls = [node.text for node in ET.fromstring(xml).findall("./{*}url/{*}loc")]
        self.assertTrue(urls)
        self.assertEqual(len(urls), len(set(urls)), "duplicate sitemap URL")
        expected = set(self.files) - {"/404.html", "/og-image.html"}
        for path in ALIASES:
            expected.remove(path if path.endswith(".html") else path + "/index.html")
        for url in urls:
            self.assertTrue(url and url.startswith(ORIGIN + "/"), url)
            path = url.removeprefix(ORIGIN)
            key = file_key(path)
            self.assertIn(key, expected, url)
            self.check_destination(self.files[key], path)
            expected.remove(key)
        self.assertFalse(expected, f"missing sitemap entries: {sorted(expected)}")
        return set(urls)

    def check_alias(self, page, alias, target):
        delay = 1 if alias in {"/app", "/download"} else 0
        self.assertEqual(page.refreshes, [f"{delay}; url={target}"], alias)
        self.assertEqual(page.canonicals, [ORIGIN + target], alias)
        self.assertEqual(page.links, [target], alias)
        self.assertFalse(page.script or page.base, alias)

    def test_alias_variants_and_all_sitemap_destinations(self):
        urls = self.check_sitemap(self.sitemap)
        visited = set()
        for alias, target in ALIASES.items():
            variants = [alias] if alias.endswith(".html") else [alias, alias + "/", alias + "/index.html"]
            for path in variants:
                with self.subTest(path=path):
                    self.assertNotIn(path, visited)
                    visited.add(path)
                    self.assertIn(ORIGIN + target, urls)
                    key = resolve(self.files, path)
                    self.assertIsNotNone(key)
                    self.check_alias(self.files[key], alias, target)
                    self.check_destination(self.files[file_key(target)], target)
                    alternate = resolve(self.files, path, prefer_html=True)
                    if path in DIRECT:
                        self.assertEqual(alternate, target)
                        self.check_destination(self.files[alternate], target)
                    else:
                        self.assertEqual(alternate, key, "unexpected HTML collision")
        self.assertEqual(len(visited), 70)

    def test_unknown_path_has_no_home_redirect(self):
        for path in ("/unknown-legacy-url", "/unknown-legacy-url/", "/unknown-legacy-url.html"):
            self.assertIsNone(resolve(self.files, path, prefer_html=True))
        error = self.files["/404.html"]
        self.assertTrue(error.noindex)
        self.assertFalse(error.refreshes or error.canonicals)

    def test_broken_refresh_is_rejected(self):
        source = (DOCS / "hilfe/index.html").read_text(encoding="utf-8")
        page = Page(source.replace("url=/support.html", "url=/"))
        self.assertEqual(page.refreshes, ["0; url=/"])
        with self.assertRaises(AssertionError):
            self.check_alias(page, "/hilfe", "/support.html")

    def test_wrong_canonical_is_rejected(self):
        source = (DOCS / "support/index.html").read_text(encoding="utf-8")
        page = Page(source.replace(ORIGIN + "/support.html", ORIGIN + "/"))
        self.assertEqual(page.canonicals, [ORIGIN + "/"])
        with self.assertRaises(AssertionError):
            self.check_alias(page, "/support", "/support.html")

    def test_missing_sitemap_destination_is_rejected(self):
        root = ET.fromstring(self.sitemap)
        entry = next(node for node in root if node.findtext("{*}loc") == ORIGIN + "/support.html")
        root.remove(entry)
        with self.assertRaisesRegex(AssertionError, "missing sitemap entries"):
            self.check_sitemap(ET.tostring(root))


if __name__ == "__main__":
    unittest.main()
