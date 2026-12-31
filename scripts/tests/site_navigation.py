"""Exercise the actual links, narrow layouts, focus, touch, evidence and non-JS fallback."""
import argparse
from pathlib import Path
from playwright.sync_api import expect, sync_playwright
from beta_visitor_journey import serve_site

ORIGIN = "https://echoelmusic.test"
MENU = {"Features":"features.html", "Artist":"artist.html", "Support":"support.html"}
CHANNELS = {"Instagram":"https://instagram.com/echoelmusic", "TikTok":"https://tiktok.com/@echoelmusic",
            "YouTube":"https://youtube.com/@echoelmusic"}


def check_page(page, name):
    page.set_viewport_size({"width":320,"height":230})
    page.goto(f"{ORIGIN}/{name}")
    nav = page.get_by_role("navigation", name="Main", exact=True)
    expect(nav.get_by_role("link")).to_have_count(3)
    expect(page.locator("dialog.menu-overlay, #navToggle")).to_have_count(0)
    logo = page.get_by_role("link", name="Echoelmusic home", exact=True)
    expect(logo).to_have_attribute("href", "/")
    expect(page.locator(".base .directory summary")).to_be_visible()
    expect(page.locator(".foot-row a")).to_have_count(4)
    logo.focus()
    for title, path in MENU.items():
        page.keyboard.press("Tab")
        link = nav.get_by_role("link", name=title, exact=True)
        expect(link).to_be_focused()
        expect(link).to_have_attribute("href",("/" if name == "404.html" else "") + path)
        assert (link.get_attribute("aria-current") == "page") == (path == name)
        rect = link.bounding_box()
        assert rect["height"]>=48 and rect["width"]>=48 and rect["x"]>=0 and rect["x"]+rect["width"]<=321, rect
        assert rect["y"]>=-1 and rect["y"]+rect["height"]<=231
        assert link.evaluate("""a => {const r = a.getBoundingClientRect();
            return a.contains(document.elementFromPoint(r.x+r.width/2, r.y+r.height/2));}""")
    page.set_viewport_size({"width":1050,"height":650})
    expect(nav.get_by_role("link",name="Support")).to_be_focused()
    page.set_viewport_size({"width":393,"height":852})
    nav.get_by_role("link",name="Features").tap()
    expect(page.locator("h1")).to_have_text("Feature matrix")


def paths(page, scripts):
    page.goto(ORIGIN)
    expect(page.locator("script[src*='sketch.js'], #play-sketch, .hero audio, .lines")).to_have_count(0)
    expect(page.locator("h1")).to_have_text("Create from Within")
    expect(page.locator(".nav-logo g path")).to_have_count(3)
    expect(page.locator(".nav-logo g path").first).to_have_css("animation-name","none")
    page.locator("footer .directory summary").press("Enter")
    guide = page.locator("footer").get_by_role("link",name="How to export stems")
    expect(guide).to_have_attribute("href","beta.html#stems")
    guide.press("Enter")
    expect(page.locator("#stems")).to_be_visible()
    page.locator(".nav-logo").tap()
    expect(page.locator(".hero")).to_be_visible()
    for destination in ("", "artist.html"):
        if destination:
            page.locator(".profile").tap()
            expect(page.locator("h1")).to_have_text("Echoel")
        for title,href in CHANNELS.items():
            a = page.locator(".channels").get_by_role("link",name=title)
            expect(a).to_have_attribute("href",href)
            expect(a).to_have_attribute("rel","noopener noreferrer")
            assert min(a.bounding_box()[dim] for dim in ("width","height"))>=48, (title, a.bounding_box())
    page.locator(".nav-links").get_by_text("Support").press("Enter")
    expect(page).to_have_url(ORIGIN+"/support.html")
    # Visitors can reach the developer without filling in a tester's bug report.
    question = page.get_by_role("link", name="Ask Echoel", exact=True)
    expect(question).to_have_attribute("href", "mailto:echoel@tropicaldrones.com?subject=Echoelmusic%20Studio%20question")
    report = page.get_by_role("link", name="Write to support", exact=True)
    assert "Build%20number" in report.get_attribute("href")
    guide = page.get_by_role("link", name="See the stem export guide")
    for link in (question, guide):
        expect(link).to_be_visible()
        assert link.bounding_box()["height"] >= 48
    guide.press("Enter")
    expect(page).to_have_url(ORIGIN + "/beta.html#stems")
    expect(page.locator("#stems")).to_be_visible()
    page.locator(".nav-links").get_by_text("Features").tap()
    expect(page.locator("h1")).to_have_text("Feature matrix")
    ids = page.locator(".entry").evaluate_all("rows=>rows.map(r=>r.id)")
    assert len(set(ids))==len(ids) and len(ids)>=196
    assert page.locator(".entry dd").count()==6*len(ids)
    assert sum(map(int,page.locator(".group>summary span").all_text_contents()))==len(ids)
    page.locator(".group>summary").filter(has_text="Motion & biofeedback").press("Enter")
    page.locator("#ST-034>summary").tap()
    expect(page.locator("#ST-034 dl")).to_be_visible()
    if not scripts:
        expect(page.locator("#filters")).to_be_hidden()
        return
    search=page.locator("#find")
    for phrase, target in (("Takte wiederholen", "019"), ("Kamerapuls", "034"),
                           ("Zuordnung", "028"), ("qqQKeinTreffer", None), ("Schuetteln", "090"),
                           ("Kammerton", "144"), ("Kopfhörer", "037")):
        search.fill(phrase)
        if target:
            expect(page.locator("#ST-" + target)).to_be_visible()
        else:
            expect(page.locator("#count")).to_contain_text("No matches")
    search.fill("pulse Camera")
    expect(page.locator("#count")).to_have_text("1 match")
    expect(page.locator("#ST-034")).to_be_visible()
    page.locator("#state").select_option("plan")
    expect(page.locator("#count")).to_contain_text("No matches")
    page.locator("#clear").tap()
    expect(search).to_be_focused()
    for state in ("plan","review","test","output","open"):
        page.locator("#state").select_option(state)
        expect(page.locator(".entry:visible").first).to_be_visible()
        assert page.locator(".entry:visible").count()==page.locator(f'.entry[data-status="{state}"]').count()
    page.goto(ORIGIN+"/features.html#ST-189")
    expect(page.locator("#ST-189 dl")).to_be_visible()
    expect(page.locator("#ST-189 summary")).to_contain_text("sales closed")
    page.goto(ORIGIN+"/features.html#ST-019")
    expect(page.locator("#ST-019 dl")).to_be_visible()
    for target in ("019", "026", "015", "021"):
        search.fill("Kammerton")
        jump=page.locator(f'.shortcuts a[href="#ST-{target}"]')
        assert min(jump.bounding_box()[dim] for dim in ("width","height"))>=48
        jump.press("Enter")
        expect(page.locator(f"#ST-{target} dl")).to_be_visible()
        expect(page.locator(f"#ST-{target}>summary")).to_be_focused()
        expect(search).to_have_value("")
    page.locator("#clear").tap()
    assert page.locator(".entry[open]").count()==0
    assert page.evaluate("document.documentElement.scrollWidth<=innerWidth")


def large_text(page, scripts):
    # A fixed negative top offset revealed the wrapped skip link over the menu.
    page.set_viewport_size({"width":320,"height":700})
    for target in ("", "one-clock.html", "artist.html", "features.html", "support.html"):
        page.goto(ORIGIN + "/" + target)
        page.evaluate("document.documentElement.style.fontSize = '200%'")
        # Firefox disables FontFaceSet promise callbacks along with page scripts.
        if scripts:
            page.wait_for_function("document.fonts.status === 'loaded'", timeout=5000)
        skip = page.locator(".skip-link")
        def above_screen():
            rect = skip.bounding_box()
            return rect["y"] + rect["height"] <= 0
        assert above_screen(), target
        skip.focus()
        expect(skip).to_be_focused()
        assert 0 <= skip.bounding_box()["y"] < 100
        page.keyboard.press("Tab")
        expect(page.locator(".nav-logo")).to_be_focused()
        assert above_screen(), target
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), target
        for item in page.locator(".nav-links a, .hero h1, .hero a").all():
            rect = item.bounding_box()
            assert rect["x"] >= 0 and rect["x"] + rect["width"] <= 321, (target,rect)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser",choices=["chromium","firefox","webkit"],required=True)
    parser.add_argument("--executable")
    args=parser.parse_args()
    docs=Path(__file__).resolve().parents[2]/"docs"
    pages=sorted(p.name for p in docs.glob("*.html") if p.name not in {"og-image.html", "consulting.html"})
    assert "/sketch.js" not in (docs/"sw.js").read_text()
    with sync_playwright() as pw:
        browser=getattr(pw,args.browser).launch(executable_path=args.executable)
        for scripts in (True,False):
            ctx=browser.new_context(service_workers="block",has_touch=True,java_script_enabled=scripts,
                                    viewport={"width":320,"height":580},reduced_motion="reduce")
            ctx.route("**/*",lambda route:serve_site(route,docs,ORIGIN))
            page=ctx.new_page()
            errors=[]
            page.on("pageerror",lambda e: errors.append(str(e)))
            # The retired service URL can only redirect home, including without JS.
            page.goto(ORIGIN + "/consulting.html")
            expect(page).to_have_url(ORIGIN + "/")
            expect(page.locator("h1")).to_have_text("Create from Within")
            if scripts:
                for name in pages:
                    try:
                        check_page(page,name)
                    except Exception as exc:
                        raise RuntimeError(f"{args.browser}: {name}") from exc
            large_text(page, scripts)
            paths(page,scripts)
            page.emulate_media(reduced_motion="no-preference")
            page.goto(ORIGIN)
            waves = page.locator(".nav-logo g path")
            expect(waves.first).to_have_css("animation-name","echo-wave")
            expect(waves.last).to_have_css("animation-iteration-count","1")
            assert not errors, errors[:2]
            ctx.close()
        browser.close()
        print(f"{args.browser}: {len(pages)} headers, keyboard, touch, resize, artist, social URLs, matrix and script-free routes passed")


if __name__=="__main__":
    main()
