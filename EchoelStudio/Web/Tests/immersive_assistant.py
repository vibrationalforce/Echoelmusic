"""Decode the assistant's stereo export independently and exercise its offline evidence and digital shop routes."""
import argparse
from array import array
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import wave
from playwright.sync_api import expect, sync_playwright

WEB = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(WEB / "Assistant"))
from build import write_outputs
from knowledge import compile_cards, HERE, ROOT


def decode(path):
    with wave.open(str(path)) as f:
        assert (f.getnchannels(),f.getsampwidth(),f.getframerate(),f.getnframes())==(2,2,24000,192000)
        frames = array("h", f.readframes(f.getnframes()))
    if sys.byteorder != "little": frames.byteswap()
    assert max(map(abs,frames)) < 10000 and max(map(abs,frames)) > 2500
    return frames


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", required=True, choices=["webkit","firefox","chromium"])
    parser.add_argument("--executable")
    args = parser.parse_args()
    cards=json.loads((HERE / "knowledge.json").read_text())
    for change in ({"repo":"other/private"},{"sha256":"0"*64},{"path":"../outside"},{"revision":"main"},{"anchor":"absent"}):
        try: compile_cards([{**cards[0], **change}], ROOT)
        except ValueError: pass
        else: raise AssertionError(change)
    with tempfile.TemporaryDirectory() as work, sync_playwright() as pw:
        file = Path(work)/"EchoelAI.html";write_outputs(portable=file)
        browser=getattr(pw,args.browser).launch(executable_path=args.executable)
        page=browser.new_page(locale="de-DE", reduced_motion="reduce", viewport={"width":320,"height":620})
        requests=[]
        page.on("request",lambda req: requests.append(req.url) if req.url.startswith(("http:","https:")) else None)
        page.goto(file.as_uri())
        expect(page.get_by_text("Friedlich gestalten",exact=False)).to_be_visible()
        page.get_by_role("searchbox").fill("Genesis")
        expect(page.locator("#knowledge-hits summary").first).to_have_text("Komposition")
        page.locator("#knowledge-hits summary").first.click()
        expect(page.locator("#knowledge-hits").get_by_text("Die Übernahme",exact=False)).to_be_visible()
        page.get_by_role("searchbox").fill("Axiome")
        page.locator('[data-task="principles"]').click()
        principle=page.get_by_role("heading",name="Kreative Grundsätze").locator("..")
        expect(principle).to_contain_text("Keine KI-generierten Demos oder Produkte.")
        expect(principle).to_contain_text("Körperdaten sind optional.")
        expect(principle).to_contain_text("Überwachung")
        links=page.get_by_role("link",name="Geprüfte Quelle öffnen")
        assert links.count()==len(cards) and all("/blob/" in link.get_attribute("href") for link in links.all())
        page.locator("#back").click();page.get_by_role("searchbox").fill("Raumklang")
        page.locator('[data-task="scene"]').click()
        expect(page.locator("canvas")).to_be_visible()
        assert page.locator("audio").evaluate("a=>a.paused")
        assert page.locator("canvas").evaluate("c=>c.getContext('2d').getImageData(360,120,1,1).data[1]>200")
        sound=[]
        for direction in ("right","left"):
            page.locator("#scene-direction").select_option(direction)
            with page.expect_download() as downloaded:
                page.get_by_role("link",name="Stereo-WAV speichern").click()
            dst=Path(work)/(direction+".wav");downloaded.value.save_as(dst);sound.append(decode(dst))
        a,b=sound
        assert a[0::2]==b[1::2] and a[1::2]==b[0::2]
        assert sum(abs(x) for x in a[:48000:2]) > 4*sum(abs(x) for x in a[1:48000:2])
        assert sum(abs(x) for x in a[-48000::2]) * 4 < sum(abs(x) for x in a[-47999::2])
        page.locator("#back").click();expect(page.locator("audio")).to_have_count(0)
        page.get_by_role("searchbox").fill("Downloads");page.locator('[data-task="shop"]').click()
        assert page.get_by_role("link",name="Digitalen Shop öffnen").get_attribute("href") == "https://echoelmusic.com/shop.html"
        assert not requests,requests
        print(args.browser,"verified five sources and invalid candidates, 8 s × 2 channels, reversed stereo samples, reduced motion, digital shop, zero outgoing HTTP")
        browser.close()


if __name__ == "__main__":
    main()
