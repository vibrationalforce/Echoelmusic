"""Exercise the actual public pages, the native modal and the human-authored track handoff."""
import argparse
from pathlib import Path

from playwright.sync_api import expect, sync_playwright
from beta_visitor_journey import serve_site


def check_page(page, origin, name):
    page.set_viewport_size({"width": 320, "height": 230})
    page.goto(f"{origin}/{name}")
    trigger = page.get_by_role("button", name="Open menu")
    trigger.focus()
    page.keyboard.press("Enter")
    dialog = page.get_by_role("dialog", name="Navigation menu")
    expect(dialog).to_be_visible()
    close = dialog.get_by_role("button", name="Close menu")
    expect(close).to_be_focused()
    page.locator("main a[href], footer a[href]").first.evaluate("(link) => link.focus()")
    expect(close).to_be_focused()
    links = dialog.get_by_role("link")
    for link in links.all():
        page.keyboard.press("Tab")
        expect(link).to_be_focused()
        bounds = link.bounding_box()
        assert bounds and bounds["height"] >= 48 and bounds["y"] >= -1
        assert bounds["y"] + bounds["height"] <= 231
    page.keyboard.press("Escape")
    expect(dialog).to_have_count(0)
    expect(trigger).to_be_focused()
    trigger.click()
    page.set_viewport_size({"width": 1050, "height": 650})
    expect(dialog).to_have_count(0)
    # The dialog close event runs after the resize and may follow the removal of its open attribute.
    expect(page.locator(".nav-links a:focus")).to_have_count(1)
    page.set_viewport_size({"width": 320, "height": 230})
    trigger.click()
    close.click()
    expect(trigger).to_be_focused()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", choices=["chromium", "firefox", "webkit"], required=True)
    parser.add_argument("--executable")
    args = parser.parse_args()
    docs = Path(__file__).resolve().parents[2] / "docs"
    pages = sorted(p.name for p in docs.glob("*.html") if 'id="menuOverlay"' in p.read_text())
    assert set(pages) == {p.name for p in docs.glob("*.html")} - {"404.html", "one-clock.html", "og-image.html"}
    origin = "https://echoelmusic.test"
    with sync_playwright() as pw:
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        ctx = browser.new_context(service_workers="block", reduced_motion="reduce")
        ctx.route("**/*", lambda route: serve_site(route, docs, origin))
        page = ctx.new_page()
        for name in pages:
            try:
                check_page(page, origin, name)
            except Exception as error:
                raise RuntimeError(f"{args.browser}: {name}") from error
        page.goto(origin)
        # No unverified musical example in the hero or in the offline cache.
        expect(page.locator("script[src*='sketch.js'], #play-sketch, .hero audio")).to_have_count(0)
        assert "/sketch.js" not in (docs / "sw.js").read_text()
        guide = page.locator(".hero").get_by_role("link", name="How to export stems")
        expect(guide).to_be_visible()
        expect(guide).to_have_attribute("href", "beta.html#stems")
        guide.focus()
        page.keyboard.press("Enter")
        expect(page.locator("#stems")).to_be_visible()
        print(f"{args.browser}: keyboard route from the hero to the stem guide passed")
        ctx.close()
        ctx = browser.new_context(java_script_enabled=False, viewport={"width":320,"height":550}, service_workers="block")
        ctx.route("**/*", lambda route: serve_site(route, docs, origin))
        page = ctx.new_page()
        page.goto(origin)
        expect(page.get_by_role("navigation", name="Main").get_by_role("link", name="Artist")).to_be_visible()
        expect(page.get_by_role("button", name="Open menu")).to_have_count(0)
        print(f"{args.browser}: {len(pages)} actual menus, low-height focus, resize and script-free navigation passed")
        browser.close()


if __name__ == "__main__":
    main()
