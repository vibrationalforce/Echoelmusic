"""Exercise the published site's beta request, export guide and FAQ with repository files served at an isolated HTTPS test origin.

    python scripts/tests/beta_visitor_journey.py --browser chromium
    python scripts/tests/beta_visitor_journey.py --browser firefox
    python scripts/tests/beta_visitor_journey.py --browser webkit

Requires Playwright and its selected browser. Use --executable for a local browser binary.
"""
import argparse
import json
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

from playwright.sync_api import sync_playwright


def serve_site(route, docs, origin):
    url = urlsplit(route.request.url)
    if f"{url.scheme}://{url.netloc}" != origin:
        route.abort()
        return
    relative = unquote(url.path).lstrip("/") or "index.html"
    source = (docs / relative).resolve()
    if not source.is_relative_to(docs) or not source.is_file():
        route.fulfill(status=404, body="File not found")
        return
    route.fulfill(path=source)


def visit_guides(page, origin, width):
    for fragment in ("request", "stems"):
        page.goto(origin + "/index.html")
        if fragment == "stems":
            page.locator(".directory summary").press("Enter")
        link = page.locator(f'a[href="beta.html#{fragment}"]')
        box = link.bounding_box()
        assert box and box["height"] >= 48, f"{fragment}: undersized touch target"
        assert box["x"] >= 0 and box["x"] + box["width"] <= width + 1
        link.focus()
        page.keyboard.press("Enter")
        page.wait_for_url(origin + "/beta.html#" + fragment)
        assert page.locator("#" + fragment).is_visible()
        if fragment == "request":
            section = page.locator("section").filter(has=page.locator("#request"))
            button = section.get_by_role("link", name="Request TestFlight access")
            mail = urlsplit(button.get_attribute("href"))
            assert mail.scheme == "mailto" and mail.path == "echoel@tropicaldrones.com"
            assert "TestFlight access" in parse_qs(mail.query)["subject"][0]
            assert section.get_by_text(mail.path, exact=True).is_visible()
        else:
            assert page.get_by_text("Export Stems…", exact=True).is_visible()


def check_faq(page, origin):
    page.goto(origin + "/faq.html")
    metadata = page.locator('script[type="application/ld+json"]').all_text_contents()
    faq = next(item for item in map(json.loads, metadata) if item.get("@type") == "FAQPage")
    answers = {q["name"]: q["acceptedAnswer"]["text"] for q in faq["mainEntity"]}
    items = page.locator("details.faq-item").all()
    assert items and len(items) == len(answers)
    for item in items:
        question = item.locator("summary")
        title = question.inner_text().strip()
        answer = item.locator(".faq-answer")
        assert not answer.is_visible()
        question.focus()
        page.keyboard.press("Enter")
        assert answer.is_visible(), title
        assert " ".join(answer.inner_text().split()) == " ".join(answers.pop(title).split()), title
        page.keyboard.press("Space")
        assert not answer.is_visible(), title
    assert not answers


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", choices=["chromium", "firefox", "webkit"], default="chromium")
    parser.add_argument("--executable")
    args = parser.parse_args()
    docs = Path(__file__).resolve().parents[2] / "docs"
    origin = "https://echoelmusic.test"
    with sync_playwright() as pw:
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        for width, scripts in ((320, True), (393, True), (1280, True), (320, False)):
            context = browser.new_context(viewport={"width": width, "height": 750},
                                          java_script_enabled=scripts, reduced_motion="reduce",
                                          service_workers="block")
            context.route("**/*", lambda route: serve_site(route, docs, origin))
            page = context.new_page()
            visit_guides(page, origin, width)
            check_faq(page, origin)
            context.close()
            print(f"{args.browser}, {width}px, scripts={scripts}: guides and FAQ passed")
        browser.close()


if __name__ == "__main__":
    main()
