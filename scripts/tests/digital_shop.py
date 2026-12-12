"""Exercise the digital catalogue, simulated payment routing and the workstation entry without making purchases."""
from argparse import ArgumentParser
import json
from pathlib import Path
import sys
from urllib.parse import urlsplit
from playwright.sync_api import expect, sync_playwright
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sales_offer import PLATFORMS, render_shop
from beta_visitor_journey import serve_site

docs = Path(__file__).resolve().parents[2] / "docs"
template = (docs / "shop.html").read_text()
catalogue = json.loads((docs / "sales-offer.json").read_text())
evidence = "ab" * 20
checkout = "https://demo-store.gumroad.com/l/sample?wanted=true"
offer = dict(state="approved", kind="desktop", product="Desktop Instrument", price_label="test price", licence="Test licence",
             checkout=checkout, release_evidence=evidence, fulfilment_evidence=evidence, approval_evidence=evidence)


def main():
    parser = ArgumentParser()
    parser.add_argument("--browser", required=True)
    parser.add_argument("--executable")
    args = parser.parse_args()
    fixtures = {key: {"state": "closed"} for key in catalogue["offers"]}
    assert render_shop(template, catalogue["offers"], catalogue["platforms"]) == template
    listings = {
        "android": ("org.example.audio", "https://play.google.com/store/apps/details?id=org.example.audio"),
        "windows": ("9ABC01234567", "https://apps.microsoft.com/detail/9ABC01234567"),
        "linux": ("org.example.Audio", "https://flathub.org/apps/org.example.Audio"),
        "macos": ("123456789", "https://apps.apple.com/app/id123456789"),
    }
    assert set(listings) == set(PLATFORMS)
    proof = dict(state="approved", release_evidence=evidence, fulfilment_evidence=evidence, approval_evidence=evidence)
    platforms = {key: dict(proof, listing_id=identifier) for key, (identifier, _) in listings.items()}
    iphone_url = "https://apps.apple.com/app/id6757957358"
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
        state = "closed"
        calls = []
        def serve(route):
            if route.request.url == checkout:
                calls.append(checkout)
                route.fulfill(content_type="text/html", body="<h1>Test checkout</h1>")
            elif urlsplit(route.request.url).path == "/shop.html":
                states = fixtures.copy()
                if state == "direct":
                    states["plugins"] = offer
                if state == "stores":
                    states["echoelmusic"] = dict(proof, kind="ios", checkout=iphone_url)
                route.fulfill(content_type="text/html", body=render_shop(
                    template, states, platforms if state == "stores" else None))
            else:
                serve_site(route, docs, uri)
        page.route("**/*", serve)
        assert page.goto(uri + "/consulting.html").status == 404
        page.goto(uri + "/shop.html")
        expect(page.get_by_text("Purchases are currently unavailable.", exact=True)).to_be_visible()
        expect(page.get_by_role("heading", name="Music tools")).to_be_visible()
        assert page.locator("main section").count() == 3
        assert page.locator('a[href*="gumroad.com"],a[href*="buy.stripe.com"]').count() == 0
        assert page.locator("audio").count() == 0
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert page.get_by_role("link", name="Open your own song in Browser Studio").get_attribute("href") == "echoelai/studio.html"
        state = "stores"
        page.reload()
        expect(page.locator("#echoelmusic").get_by_role("link", name="View on the App Store")).to_have_attribute("href", iphone_url)
        store_links = page.locator("#store-links a")
        assert sorted(store_links.evaluate_all("links => links.map(a => a.href)")) == sorted(url for _, url in listings.values())
        assert all(link.is_visible() and link.bounding_box()["height"] >= 48 for link in store_links.all())
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert not calls
        state = "direct"
        page.reload()
        assert page.locator("#store-links a").count() == 0
        purchase = page.get_by_role("link", name="Buy Desktop Instrument · test price")
        assert page.locator("#plugins").get_by_role("link", name="Buy Desktop Instrument · test price").count() == 1
        assert page.get_by_text("Purchases are currently unavailable.", exact=True).count() == 0 and not calls
        assert page.locator("main a[href*='gumroad.com']").count() == 1
        purchase.click()
        expect(page.get_by_role("heading", name="Test checkout")).to_be_visible()
        assert calls == [checkout]
        browser.close()
        print(args.browser, "legacy URL, workstation entry, five store links and one simulated checkout passed")


if __name__ == "__main__":
    main()
