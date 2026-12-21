"""Exercise the hosted, portable and native-bridge task flows with real browser engines."""
import argparse
from pathlib import Path
import tempfile
from urllib.parse import urlsplit
import sys
from playwright.sync_api import sync_playwright, expect

WEB = Path(__file__).resolve().parents[1]
DOCS = WEB.parents[1] / "docs"
sys.path.insert(0, str(WEB / "Assistant"))
from build import write_outputs

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True, choices=["webkit","firefox","chromium"])
    parser.add_argument("--executable")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work, sync_playwright() as pw:
        path = Path(work)
        artifact = path / "EchoelAI.html"
        write_outputs(path / "site", artifact)
        for file in ("echoelai/index.html","echoelai/rehearsal.html","echoelai/studio.html","live/index.html"):
            assert (DOCS / file).read_bytes() == (path / "site" / file).read_bytes(), file
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        ctx = browser.new_context(locale="de-DE", viewport={"width":320,"height":620}, service_workers="block")
        outside = []
        def serve(route):
            uri = urlsplit(route.request.url)
            if uri.hostname != "studio.test":
                if uri.scheme in ("https","http"): outside.append(uri.hostname)
                route.abort()
                return
            file = DOCS / uri.path.lstrip("/")
            if file.is_dir(): file = file / "index.html"
            if file.is_file(): route.fulfill(path=file,content_type="text/html; charset=utf-8")
            else: route.abort()
        ctx.route("https://**/*", serve)
        page = ctx.new_page()
        origin = "https://studio.test/echoelai/"
        page.goto(origin)
        expect(page.get_by_role("button", name="Musik machen")).to_be_visible()
        assert page.locator("#choices button").count() == 3
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert page.get_by_role("button", name="Kanäle verwalten").count() == 0
        search = page.get_by_role("searchbox")
        for query, pick in (("Ich will meinen Stream ansehen","Streams ansehen"),("Ich möchte Käufe wiederherstellen","Käufe und Zugang"),
                            ("Marketing","Ankündigung entwerfen"),("jam","Zusammenarbeiten"),("Stream","Streams ansehen")):
            search.fill(query)
            expect(page.get_by_role("button",name=pick)).to_be_visible()
        search.fill("unknown task")
        expect(page.get_by_role("status")).to_contain_text("Kein Treffer")
        search.fill("Marketing");search.press("Enter")
        expect(page.locator("#heading")).to_be_focused()
        page.get_by_label("Titel der Sendung").fill("Hamburg <live>")
        page.locator("#watch-url").fill("https://www.twitch.tv/settings")
        page.get_by_role("button",name="Entwurf erstellen").click()
        expect(page.locator("#draft-text")).to_be_hidden()
        page.locator("#watch-url").fill("https://www.youtube.com/watch?v=abcdefghijk&tracking=remove")
        page.get_by_role("button",name="Entwurf erstellen").click()
        assert page.locator("#draft-text").input_value().endswith("https://www.youtube.com/watch?v=abcdefghijk")
        page.locator("#draft-text").fill("Edited draft")
        page.locator("#lang").select_option("en")
        assert page.locator("#draft-text").input_value()=="Edited draft"
        page.locator("#back").click()
        expect(page.get_by_role("button",name="Draft an announcement")).to_be_focused()
        search.fill("stripe");search.press("Enter")
        page.locator("#provider").select_option(label="Stripe")
        assert page.get_by_role("link",name="Open provider").get_attribute("href")=="https://dashboard.stripe.com/"
        page.locator("#back").click()
        search.fill("purchase");search.press("Enter")
        expect(page.get_by_role("link",name="Ask about a purchase")).to_be_visible()
        expect(page.get_by_role("link",name="See current product offer")).to_have_count(0)
        page.locator("#back").click()
        search.fill("jam");search.press("Enter");page.get_by_role("button",name="Share a viewing list").click()
        expect(page.locator("details")).to_have_attribute("open","")
        page.goto(origin);page.locator('[data-task="show"]').click();page.locator("#body button").click()
        expect(page.locator("#prepare")).to_be_visible()
        page.goto(origin);page.locator('[data-task="music"]').click();expect(page.locator("#open-zip")).to_be_visible()
        page.goto(artifact.as_uri());page.locator("#lang").select_option("de")
        page.locator('[data-task="music"]').click()
        expect(page.frame_locator("#retained-mixer").locator("#open-zip")).to_be_visible()
        page.locator("#back").click();expect(page.locator("#retained-mixer")).to_be_hidden()
        page.locator('[data-task="watch"]').click()
        watch=page.frame_locator("#body iframe")
        watch.locator("#address").fill("https://youtu.be/abcdefghijk")
        watch.locator("#source button").click();expect(watch.get_by_role("button",name="Load YouTube player")).to_be_visible()
        page.locator("#back").click()
        page.locator('[data-task="show"]').click();page.locator("#body button").click()
        inside=page.frame_locator("#body iframe");inside.locator("#prepare").click()
        inside.locator("#start").click();expect(inside.locator("#message")).to_contain_text("Rehearsing locally")
        inside.locator("#end").click()
        assert not outside, outside
        # Same local entry resource, with the whitelisted navigation requests observed at the boundary.
        native = ctx.new_page()
        native.add_init_script("window.routes=[];Object.defineProperty(window,'webkit',{configurable:true,value:{messageHandlers:{echoelAction:{postMessage:id=>window.routes.push(id)}}}});")
        native.goto(origin)
        native.set_viewport_size({"width": 320, "height": 620})
        large = native.add_style_tag(content="html{font-size:200%!important}button{font-size:32px!important}")
        native.locator("#more summary").click()
        assert native.evaluate("document.documentElement.scrollWidth <= innerWidth")
        for control in native.locator("header select, #home button:visible").all():
            assert control.evaluate("""e => {
                const r = e.getBoundingClientRect();
                return r.left >= 0 && r.right <= innerWidth && r.height >= 44 && e.scrollWidth <= e.clientWidth + 1;
            }""")
        native.locator("#more summary").click()
        large.evaluate("e => e.remove()")
        for task, onward, expected in (("music",None,"music"),("watch",None,"watch"),("purchase",None,"purchase"),("show","Sendung einrichten","stage"),("show","Lokale Probe öffnen","rehearsal"),("collab","Jam in der Nähe öffnen","collab")):
            native.locator("#request").fill(task if task in ("show","music","watch","purchase","collab") else expected)
            native.locator('[data-task="'+task+'"]').click()
            if onward: native.get_by_role("button",name=onward).click()
            assert native.evaluate("window.routes.at(-1)")==expected
            if onward:native.locator("#back").click()
        for prompt in ("Musikclips", "Reels", "music clips", "Video Sampler", "MPE", "Pads", "Break Beat", "Echoel Layer", "Reel"):
            native.locator("#request").fill(prompt)
            hit = native.locator("#knowledge-hits details").filter(has_text="Film Director")
            hit.locator("summary").click()
            hit.get_by_role("button", name="Film Director öffnen").click()
            assert native.evaluate("window.routes.at(-1)") == "film"
        for prompt in ("Earshot", "Real SFX", "Openverse", "Geräusche", "sound effects"):
            native.locator("#request").fill(prompt)
            hit = native.locator("#knowledge-hits details").filter(has_text="Film Sound")
            hit.locator("summary").click()
            hit.get_by_role("button", name="Film Sound öffnen").click()
            assert native.evaluate("window.routes.at(-1)") == "filmSound"
        assert not outside, outside
        print(args.browser,"hosted & portable tools, bilingual search, draft, purchase gate, local rehearsal, collaboration and eight native route requests passed")
        browser.close()

if __name__=="__main__":
    main()
