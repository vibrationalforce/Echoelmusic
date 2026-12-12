"""Exercise the digital catalogue, simulated payment routing and the workstation entry without making purchases."""
from argparse import ArgumentParser
import json
from pathlib import Path
import sys
from urllib.parse import urlsplit
from playwright.sync_api import expect, sync_playwright
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sales_offer import render_shop
from beta_visitor_journey import serve_site

docs = Path(__file__).resolve().parents[2] / "docs"
template = (docs / "shop.html").read_text()
closed = json.loads((docs / "sales-offer.json").read_text())["offers"]
evidence = "ab" * 20
checkout = "https://demo-store.gumroad.com/l/sample?wanted=true"
offer = dict(state="approved", kind="desktop", product="Desktop Instrument", price_label="test price", licence="Test licence",
             checkout=checkout, release_evidence=evidence, fulfilment_evidence=evidence, approval_evidence=evidence)


def main():
    parser = ArgumentParser()
    parser.add_argument("--browser", required=True)
    parser.add_argument("--executable")
    args = parser.parse_args()
    fixtures = {key: {"state": "closed"} for key in closed}
    assert render_shop(template, closed) == template
    for changes in ({"echoelai": offer, "plugins": offer}, {"plugins": {**offer, "checkout": checkout + "&email=person"}},
                    {"plugins": {**offer, "checkout": "https://example.com/l/sample?wanted=true"}},
                    {"plugins": {**offer, "approval_evidence": ""}}):
        try:
            render_shop(template, {**fixtures, **changes})
        except ValueError:
            pass
        else:
            raise AssertionError(changes)
    uri = "https://echoelmusic.test"
    with sync_playwright() as pw:
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        page = browser.new_page(viewport={"width": 320, "height": 640}, java_script_enabled=False)
        paid = False
        calls = []
        def serve(route):
            if route.request.url == checkout:
                calls.append(checkout)
                route.fulfill(content_type="text/html", body="<h1>Test checkout</h1>")
            elif urlsplit(route.request.url).path == "/shop.html":
                states = {**fixtures, "plugins": offer} if paid else fixtures
                route.fulfill(content_type="text/html", body=render_shop(template, states))
            else:
                serve_site(route, docs, uri)
        page.route("**/*", serve)
        assert page.goto(uri + "/consulting.html").status == 404
        page.goto(uri + "/shop.html")
        expect(page.get_by_text("Purchases are currently unavailable.", exact=True)).to_be_visible()
        expect(page.get_by_role("heading", name="Workstation and plug-ins")).to_be_visible()
        assert page.locator("main section").count() == 3
        assert page.locator('a[href*="gumroad.com"],a[href*="buy.stripe.com"]').count() == 0
        assert page.locator("audio").count() == 0
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert page.get_by_role("link", name="Open your own song in Browser Studio").get_attribute("href") == "echoelai/studio.html"
        paid = True
        page.reload()
        purchase = page.get_by_role("link", name="Buy Desktop Instrument · test price")
        assert page.locator("#plugins").get_by_role("link", name="Buy Desktop Instrument · test price").count() == 1
        assert page.get_by_text("Purchases are currently unavailable.", exact=True).count() == 0 and not calls
        assert page.locator("main a[href*='gumroad.com']").count() == 1
        purchase.click()
        expect(page.get_by_role("heading", name="Test checkout")).to_be_visible()
        assert calls == [checkout]
        browser.close()
        print(args.browser, "legacy URL, workstation entry, three product states and one simulated checkout passed")


if __name__ == "__main__":
    main()
