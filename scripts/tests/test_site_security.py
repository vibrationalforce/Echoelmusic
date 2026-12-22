"""Read-only checks for the static site. Run python3 -B scripts/tests/test_site_security.py."""
import base64
import hashlib
from html.parser import HTMLParser
from pathlib import Path
import sys
import unittest
from urllib.parse import urljoin, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_site_transport import describe

DOCS = Path(__file__).resolve().parents[2] / "docs"
ORIGIN = "https://echoelmusic.com"
SCRIPTS = {"/shared.js", "/features.js", "/sync/share.js"}


def digest(data):
    return "sha384-" + base64.b64encode(hashlib.sha384(data).digest()).decode()


def source(text):
    return "'" + digest(text.encode()) + "'"


class Document(HTMLParser):
    def __init__(self, html):
        super().__init__()
        self.tags = []
        self.blocks = {"style": set(), "script": set()}
        self.block = None
        self.feed(html)
        self.close()

    def handle_starttag(self, name, attrs):
        values = dict(attrs)
        self.tags.append((name, values))
        if name == "style" or (name == "script" and "src" not in values
                               and values.get("type") != "application/ld+json"):
            self.block = name

    def handle_data(self, data):
        if self.block:
            self.blocks[self.block].add(source(data))

    def handle_endtag(self, name):
        if name == self.block:
            self.block = None


class SiteSecurity(unittest.TestCase):
    def test_hybrid_transport_requires_evidence(self):
        session = "* SSL connection using TLSv1.3 / TLS_AES_256_GCM_SHA384 / X25519MLKEM768 / EC"
        issuer = "\n*  issuer: CN=Fixture CA"
        self.assertEqual(describe(session + issuer)[1], 0)
        for incomplete in ("", session, issuer, session + issuer + " Proxy",
                           session.replace("X25519MLKEM768", "X25519") + issuer):
            self.assertEqual(describe(incomplete)[1], 2)

    def test_published_html(self):
        headers = (DOCS / "_headers").read_text()
        pages = [p for p in DOCS.rglob("*.html")
                 if p.relative_to(DOCS).parts[0] not in {"dev", "adr", "research"}]
        self.assertIn(DOCS / "index.html", pages)
        for page in pages:
            with self.subTest(page=page.relative_to(DOCS)):
                self.check_page(page, headers)

    def check_page(self, page, headers):
        doc = Document(page.read_text(encoding="utf-8"))
        policies = [a["content"] for t, a in doc.tags
                    if t == "meta" and a.get("http-equiv", "").lower() == "content-security-policy"]
        self.assertEqual(len(policies), 1)
        directives = {}
        for rule in policies[0].split(";"):
            key, *tokens = rule.split()
            self.assertNotIn(key, directives)
            directives[key] = set(tokens)
        for key in ["default-src", "base-uri", "form-action"]:
            self.assertEqual(directives[key], {"'none'"})
        self.assertIn("upgrade-insecure-requests", directives)
        external = False
        attrs = set()
        redirect = False
        for tag, a in doc.tags:
            self.assertNotIn(tag, {"base", "form", "iframe", "embed", "object"})
            self.assertFalse(any(k.startswith("on") for k in a))
            if "style" in a:
                attrs.add(source(a["style"]))
            if tag == "meta" and a.get("http-equiv", "").lower() == "refresh":
                redirect = True
                self.assertRegex(a["content"], r"^[01]; url=/(?:[a-z-]+[.]html)?$")
            if tag == "script" and "src" in a:
                external = True
                url = urlsplit(urljoin(ORIGIN + "/" + page.relative_to(DOCS).as_posix(), a["src"]))
                self.assertEqual((url.scheme, url.netloc), ("https", "echoelmusic.com"))
                self.assertIn(url.path, SCRIPTS)
                self.assertEqual(a.get("integrity"), digest((DOCS / url.path[1:]).read_bytes()))
        if redirect:
            self.assertFalse(any(tag == "script" for tag, _ in doc.tags))
            self.assertEqual(set(directives), {"default-src", "base-uri", "form-action",
                                                "upgrade-insecure-requests"})
            return
        scripts = doc.blocks["script"] | ({"'self'"} if external else set())
        self.assertEqual(directives["script-src"], scripts or {"'none'"})
        self.assertEqual(directives["script-src-attr"], {"'none'"})
        self.assertEqual(directives["style-src"], doc.blocks["style"] | {"'self'"})
        self.assertEqual(directives["style-src-attr"], attrs | {"'unsafe-hashes'"} if attrs else {"'none'"})
        for token in doc.blocks["script"]:
            self.assertIn(token, headers)
        for name in ("connect-src", "worker-src", "font-src", "manifest-src"):
            self.assertLessEqual(directives.get(name, set()), {"'self'"})
        self.assertLessEqual(directives.get("img-src", set()), {"'self'", "data:"})


if __name__ == "__main__":
    unittest.main()
