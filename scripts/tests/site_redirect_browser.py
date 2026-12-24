"""Navigate repository files in isolation. No deployed site or Google account is used."""
import mimetypes
import re
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright
from test_site_redirects import ALIASES, DIRECT, DOCS, ORIGIN, resolve


LOCAL = "https://pages.invalid"
ROOT = DOCS.resolve()
FILES = {
    "/" + p.relative_to(DOCS).as_posix(): p
    for p in DOCS.rglob("*")
    if p.is_file() and p.resolve().is_relative_to(ROOT)
    and p.relative_to(DOCS).parts[0] not in {"dev", "adr", "research"}
}


def exercise(browser, javascript):
    ctx = browser.new_context(java_script_enabled=javascript, service_workers="block")
    ctx.set_default_timeout(6000)
    external = []
    prefer_html = False

    def serve(route):
        req = route.request
        url = urlsplit(req.url)
        if req.method != "GET" or url.scheme != "https" or url.netloc != "pages.invalid":
            external.append(url.hostname)
            return route.abort()
        name = resolve(FILES, url.path, prefer_html=prefer_html)
        if not name:
            return route.fulfill(status=404, content_type="text/html", path=FILES["/404.html"])
        kind = mimetypes.guess_type(name)[0] or "application/octet-stream"
        if kind.startswith("text/"):
            kind += "; charset=utf-8"
        return route.fulfill(content_type=kind, path=FILES[name])

    ctx.route("**/*", serve)
    page = ctx.new_page()

    def check(path, destination, displayed):
        try:
            page.goto(LOCAL + path, wait_until="commit")
            page.wait_for_url(LOCAL + displayed, wait_until="domcontentloaded")
            expect(page.locator("main h1")).to_be_visible()
            canonical = re.escape(ORIGIN) + ("/?" if destination == "/" else re.escape(destination))
            expect(page.locator("link[rel=canonical]")).to_have_attribute("href", re.compile("^" + canonical + "$"))
            assert page.url == LOCAL + displayed
            return page.locator("main").inner_text()
        except Exception as exc:
            raise AssertionError(f"{path} expected {destination}, got {page.url}") from exc

    try:
        # Keep a reference for the three paths where a host may serve the HTML file directly.
        reference = {}
        visited = set()
        for alias, target in sorted(ALIASES.items()):
            paths = [alias] if alias.endswith(".html") else [alias, alias + "/", alias + "/index.html"]
            for path in paths:
                text = check(path, target, target)
                if path in DIRECT:
                    reference[path] = text
                visited.add(path)
        assert len(visited) == 70
        prefer_html = True
        for path in sorted(DIRECT):
            assert check(path, ALIASES[path], path) == reference[path], path
        unknown = LOCAL + "/unknown-legacy-url"
        response = page.goto(unknown)
        assert response.status == 404 and page.url == unknown
        expect(page.locator("meta[name=robots]")).to_have_attribute("content", re.compile("noindex", re.I))
        expect(page.locator("main h1")).to_be_visible()
        assert not external, external
        print(f"PASS {browser.browser_type.name} JS={javascript} · 70 alias paths, 3 direct responses, 404", flush=True)
    finally:
        ctx.close()


if __name__ == "__main__":
    with sync_playwright() as pw:
        for engine in (pw.chromium, pw.firefox, pw.webkit):
            browser = engine.launch(headless=True)
            try:
                for enabled in (False, True):
                    exercise(browser, enabled)
            finally:
                browser.close()
