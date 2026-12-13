"""Exercise the compiled private page and the portable Jam with no external service."""
import argparse
from pathlib import Path
import tempfile
import subprocess
import sys
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1] / "WorldJam"
instrument = """
window.audit={audio:0, rtc:0, mic:0, stored:0, pcm:null};
if (window.AudioContext) {
    window.AudioContext = class extends window.AudioContext {
        constructor(...args){ super(...args); audit.audio++; }
        createBuffer(...args) { const data=super.createBuffer(...args);audit.pcm=data;return data; }
    };
}
if (window.RTCPeerConnection) {
    window.RTCPeerConnection=class extends window.RTCPeerConnection {
        constructor(...args){ super(...args);audit.rtc++; }
    };
}
if(navigator.mediaDevices) navigator.mediaDevices.getUserMedia = () => { audit.mic++;throw Error('mic'); };
Storage.prototype.setItem = () => { audit.stored++; throw Error('storage'); };
window.jump = 0;
const originalNow=Date.now.bind(Date);
Date.now=()=>originalNow()+window.jump;
"""


def exercise(browser, path, standalone, offline_sound):
    page = browser.new_page(viewport={"width":320,"height":680}, reduced_motion="reduce")
    errors, requests = [], []
    page.set_default_timeout(6000)
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("request", lambda r: requests.append(r.url) if not r.url.startswith("file:") else None)
    page.add_init_script(instrument)
    if offline_sound:
        # Keep the browser's real buffer generation. An offline context has no physical output.
        page.add_init_script("""
        window.AudioContext = class extends OfflineAudioContext {
          constructor(){ super(2, 24000, 24000); }
          get state(){return "running";}
          resume(){return Promise.resolve();}
          close(){return Promise.resolve();}
          createBuffer(...args){const result=super.createBuffer(...args); audit.pcm=result;return result;}
        };
        """)
    page.goto(path.as_uri())
    assert page.locator("#r-mode option").count() == (2 if standalone else 3)
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    assert page.evaluate("audit.audio===0 && audit.mic===0 && audit.rtc===0")
    assert not page.is_checked("#r-sound")
    assert page.input_value("#r-pace") == "free"
    page.select_option("#r-target","hand")
    page.locator("#r-start").focus()
    page.keyboard.press("Enter")
    assert page.is_visible("#r-stop")
    assert page.is_visible("#r-anchor")
    assert page.evaluate("document.activeElement.id==='r-stop'")
    assert page.locator("#r-stop").bounding_box()["height"] >= 48
    still = page.locator("#r-orb").evaluate("a=>getComputedStyle(a).transform")
    page.wait_for_timeout(300)
    assert page.locator("#r-orb").evaluate("a=>getComputedStyle(a).transform") == still
    if not standalone:
        page.click("#host")
        assert page.evaluate("audit.rtc === 0")
    page.keyboard.press("Escape")
    assert page.is_visible("#r-start")
    assert page.input_value("#r-target") == "skip"
    assert page.inner_text("#r-anchor") == ""
    page.select_option("#r-pace","short")
    page.check("#r-sound")
    page.select_option("#r-mode","utc")
    assert not page.is_checked("#r-sound")
    assert page.input_value("#r-pace") == "free"
    page.select_option("#r-pace","long")
    page.click("#r-start")
    assert page.is_visible("#r-stop")
    page.evaluate("window.jump=6000")
    page.wait_for_selector("#r-start")
    assert page.input_value("#r-mode") == "solo"
    page.select_option("#r-pace","short")
    page.click("#r-start")
    for _ in range(60):
        if page.inner_text("#r-cue").lower() in ["ausatmen", "breathe out"]:
            break
        page.wait_for_timeout(100)
    else:
        raise AssertionError("Missing second phase")
    page.evaluate("""Object.defineProperty(document,'hidden',{value:true, configurable:true});
      document.dispatchEvent(new Event('visibilitychange'));delete document.hidden""")
    assert page.is_hidden("#r-stop")
    assert page.input_value("#r-pace") == "free"
    assert page.evaluate("audit.audio===0 && audit.mic===0 && audit.rtc===0 && audit.stored===0")
    if standalone:
        page.check("#r-sound")
        page.click("#r-start")
        for _ in range(50):
            if page.evaluate("audit.pcm!==null"):
                break
            page.wait_for_timeout(100)
        assert page.evaluate("audit.pcm!==null"), page.inner_text("#r-cue")
        pcm = page.evaluate("""() => {
            const b=audit.pcm;
            return [b.length,b.sampleRate,b.numberOfChannels,...[0,1].map(ch=>
              b.getChannelData(ch).reduce((a,v)=>Math.max(a,Math.abs(v)),0))];
        }""")
        assert pcm[:3]==[240000,24000,2] and all(0.02<v<0.055 for v in pcm[3:]),pcm
        page.click("#r-stop")
        assert not page.is_checked("#r-sound")
        assert page.evaluate("audit.mic===0 && audit.rtc===0 && audit.stored===0")
    if not standalone:
        page.locator("#steps button").first.click()
        page.select_option("#r-target","belly")
        page.click("#r-start")
        page.evaluate("window.dispatchEvent(new Event('echoelShield'))")
        assert page.is_hidden("#r-stop")
        assert page.input_value("#r-target") == "skip"
        assert page.locator("#steps button").first.get_attribute("aria-pressed") == "true"
    assert not errors and not requests, (errors,requests)
    page.close()


def simulated_clock(browser, out):
    # Feed the existing Jam owner a session object. Do not start ICE or claim a network test.
    source = out.read_text()
    assert source.count("  const wave = echoelResonance(") == 1
    test = out.with_name("clock.html")
    test.write_text(source.replace("  const wave = echoelResonance(", """
      const real = now();
      window.fakeNow = real;
      Object.defineProperty(performance, "now", {value:()=>window.fakeNow});
      window.outbound = [];
      window.linkFixture=(host, drift)=>{
        ui("mic").disabled=false;
        const local = now();
        const probes=Array.from({length:3}, () => ({rtt:44, offset:drift, at:local}));
        window.linkState=session={host, bpm:150, probes, hostAnchor:local-1600+(host?0:drift),
             channel:{readyState:"open", bufferedAmount:0, send(raw){outbound.push(raw)}},
             pc:{connectionState:"connected"}};
      };
      const wave = echoelResonance("""))
    pages = []
    try:
        for host,offset in [(True,0),(False,3200)]:
            p = browser.new_page()
            p.set_default_timeout(3000)
            p.goto(test.as_uri())
            pages.append(p)
            p.evaluate("([host,d])=>linkFixture(host,d)", [host,offset])
            p.select_option("#r-mode","jam")
            assert p.is_hidden("#r-target-row") and p.is_hidden("#r-sound-row")
            p.select_option("#r-picture","wave")
            p.click("#r-start")
            assert p.is_visible("#r-stop")
            assert p.inner_text("#r-cue")=="Phrase · rising"
            assert abs(float(p.eval_on_selector("#r-orb","o=>o.style.transform.slice(6,-1)"))-.66) < .001
            p.click("#mic")
            assert "Stop Resonance" in p.inner_text("#status")
            for _ in range(3):
                p.evaluate("window.fakeNow+=600")
                p.wait_for_timeout(120)
            assert p.inner_text("#r-cue")=="Phrase · falling"
            assert p.evaluate("outbound.length===0")
        pages[0].evaluate('linkState.pc.connectionState="disconnected"')
        pages[1].evaluate("linkState.hostAnchor+=300")
        for p in pages:
            p.wait_for_selector("#r-start")
            assert p.input_value("#r-mode") == "solo"
            assert p.evaluate("outbound.length===0")
        print("Simulated two-clock phase, microphone exclusion, disconnect and offset jump passed")
    finally:
        for p in pages:
            p.close()


def pictures(browser, path):
    page = browser.new_page(viewport={"width":320,"height":620}, reduced_motion="no-preference")
    page.set_default_timeout(4000)
    page.goto(path.as_uri())
    assert page.input_value("#r-picture") == "still"
    assert page.is_hidden("#r-freeze")
    def orb():
        return page.locator("#r-orb").evaluate(
            "e=>[getComputedStyle(e).transform,getComputedStyle(e).backgroundImage]")
    for hz, up, nm, rgb in [(147,42,464,"84 88 219"),(220,41,620,"154 84 89"),
                            (330,41,413,"127 84 175"),(440,40,620,"154 84 89")]:
        page.select_option("#r-tone", str(hz))
        label=page.inner_text("#r-spectrum")
        assert f"+{up} " in label and f"{nm} nm" in label
        assert page.eval_on_selector("#r-orb","e=>e.style.getPropertyValue('--tone')") == rgb
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    page.click("#r-start")
    initial = orb()
    page.wait_for_timeout(380)
    assert orb()==initial and page.is_hidden("#r-freeze")
    page.click("#r-stop")
    assert page.input_value("#r-tone")=="147"
    page.select_option("#r-picture", "depth")
    page.click("#r-start")
    assert page.is_visible("#r-display.depth") and page.is_hidden("#r-freeze")
    assert not page.evaluate("document.getAnimations().length")
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    page.click("#r-stop")
    page.select_option("#r-picture", "none")
    page.click("#r-start")
    assert page.is_hidden("#r-halo") and page.is_visible("#r-stop")
    assert page.is_visible("#r-cue") and page.is_hidden("#r-spectrum")
    page.click("#r-stop")
    for system in [True,False]:
        page.select_option("#r-picture","wave")
        page.click("#r-start")
        first = orb()
        page.wait_for_timeout(500)
        assert orb()!=first
        assert page.locator("#r-freeze").bounding_box()["height"] >= 48
        if system:
            page.emulate_media(reduced_motion="reduce")
            page.wait_for_selector("#r-freeze",state="hidden")
            page.emulate_media(reduced_motion="no-preference")
        else:
            page.click("#r-freeze")
            assert page.evaluate("document.activeElement.id==='r-stop'")
        frozen=orb()
        page.wait_for_timeout(320)
        assert orb()==frozen and page.is_hidden("#r-freeze")
        page.click("#r-stop")
        assert page.input_value("#r-picture")=="still"
    page.close()


def main(args):
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as pw:
        settings = {"executable_path":args.chromium} if args.chromium else {}
        if args.offline_sound:
            print("Offline PCM generation only. No live output test.")
        browser = getattr(pw,args.engine).launch(**settings)
        for private in [True,False]:
            out=Path(tmp)/"page.html"
            cmd=[sys.executable, root / ("private.py" if private else "standalone.py"),out]
            subprocess.run(cmd+(["--lang","de"] if private else []),check=True)
            exercise(browser,out,private,args.offline_sound)
            pictures(browser,out)
            print(args.engine, "private" if private else "World Jam", "passed")
        simulated_clock(browser,out)
        browser.close()


if __name__ == "__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--engine",choices=["chromium","firefox","webkit"],default="chromium")
    cli.add_argument("--chromium")
    cli.add_argument("--offline-sound",action="store_true")
    main(cli.parse_args())
