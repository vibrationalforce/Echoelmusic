"""Private development smoke test. Requires Playwright and Chromium (no product dependencies)."""
from io import BytesIO
from math import sin, tau
import os
from pathlib import Path
from struct import pack
import wave
from playwright.sync_api import sync_playwright, expect

def fixture():
    b=BytesIO()
    with wave.open(b,"wb") as w:
        w.setparams((2,2,24000,0,"NONE","not compressed"))
        w.writeframes(b"".join(pack("<hh", x, -x) for i in range(24000*3)
            for x in [round(14000 * sin(tau*133*i/24000)) if i%10000<1700 else 0]))
    return b.getvalue()

def media(page):
    page.locator("#wav").set_input_files({"name":"source.wav","mimeType":"audio/wav","buffer":fixture()})
    expect(page.locator("#status")).to_contain_text("WAV ist bereit")
    page.locator("#sound").evaluate("(a)=>a.play()")
    page.locator("#sound").evaluate("(a)=>new Promise((resolve,reject)=>{const end=performance.now()+4000;const poll=()=>a.currentTime>.18?resolve(true):performance.now()>end?reject(new Error('WAV clock stopped')):requestAnimationFrame(poll);poll();})")

def run(browser, gpu):
    page=browser.new_page(viewport={"width":320,"height":740})
    urls=[];errors=[]
    page.on("request", lambda r: urls.append(r.url))
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.goto(Path(__file__).with_name("index.html").as_uri())
    expect(page.get_by_role("heading",name="Wasserbecken")).to_be_visible()
    expect(page.get_by_role("button",name="Bewegung")).to_have_attribute("aria-pressed","false")
    expect(page.get_by_role("button",name="Impuls Mitte")).to_be_disabled()
    expect(page.locator("#sound")).to_be_hidden()
    assert page.locator("body").evaluate("(b)=>b.scrollWidth <= innerWidth")
    expect(page.locator("#render-info")).to_have_text("Wasseroberfläche · WebGL" if gpu else "Vereinfachte Ringansicht · kein WebGL")
    scene=page.locator("#surface" if gpu else "#fallback")
    if gpu and os.getenv("SCREENSHOT"):
        page.screenshot(path=os.getenv("SCREENSHOT"),full_page=True)
    still=scene.screenshot()
    media(page)
    assert scene.screenshot()==still
    page.get_by_role("button",name="Bewegung").focus()
    page.keyboard.press("Space")
    expect(page.get_by_role("button",name="Bewegung")).to_have_attribute("aria-pressed","true")
    # No manual impulse yet: the selected WAV alone must move the field.
    page.wait_for_timeout(165)
    assert scene.screenshot()!=still
    page.get_by_role("button",name="Impuls seitlich").click()
    page.wait_for_timeout(145)
    assert scene.screenshot()!=still
    page.get_by_role("button",name="Bewegung").click()
    frozen=scene.screenshot()
    before=page.locator("#sound").evaluate("(a)=>a.currentTime")
    page.wait_for_timeout(180)
    assert scene.screenshot()==frozen
    assert page.locator("#sound").evaluate("(a)=>a.currentTime")>before
    page.emulate_media(reduced_motion="reduce")
    expect(page.get_by_role("button",name="Bewegung")).to_be_disabled()
    expect(page.get_by_role("button",name="Impuls Mitte")).to_be_disabled()
    expect(page.locator("#status")).to_contain_text("reduzierte Bewegung")
    page.locator("#wav").set_input_files({"name":"bad.wav","mimeType":"audio/wav","buffer":b"invalid"})
    expect(page.locator("#status")).to_contain_text("gültige WAV")
    expect(page.locator("#sound")).to_be_hidden()
    assert all(not u.startswith(("http:","https:","ws:","wss:")) for u in urls),urls
    assert not errors,errors
    page.close()

with sync_playwright() as p:
    path=os.getenv("CHROMIUM","/usr/bin/chromium")
    for gpu,args in [(True,["--use-gl=angle","--use-angle=swiftshader","--enable-unsafe-swiftshader"]),
                     (False,["--disable-webgl"])]:
        browser=p.chromium.launch(executable_path=path,args=args)
        run(browser,gpu);browser.close()
        print(("WebGL" if gpu else "Canvas")+": local WAV + frozen geometry + keyboard + reduced motion + malformed WAV + no network PASS")
