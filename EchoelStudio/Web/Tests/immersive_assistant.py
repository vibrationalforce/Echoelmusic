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
        assert page.locator("audio").get_attribute("src") is None
        save=page.get_by_role("link",name="Stereo-WAV speichern")
        expect(save).to_have_count(0)
        source=page.locator("#own-recording")
        source.set_input_files(dict(name="bad.wav",mimeType="audio/wav",buffer=b"not a wav"))
        expect(page.get_by_text("Wähle eine gültige",exact=False)).to_be_visible()
        expect(save).to_have_count(0)
        # A non-musical PCM test vector exists only in this temporary test directory.
        pcm=array("h",[(n*739)%12001-6000 for n in range(192000)])
        if sys.byteorder!="little": pcm.byteswap()
        original=Path(work)/"input.wav"
        with wave.open(str(original),"wb") as w:
            w.setparams((1,2,24000,0,"NONE","not compressed"))
            w.writeframes(pcm.tobytes())
        if sys.byteorder!="little": pcm.byteswap()
        source.set_input_files(original)
        expect(save).to_be_visible()
        selector = page.locator("#scene-direction")
        expect(selector).to_be_visible()
        expect(selector).to_be_enabled()
        expect(selector).to_have_value("right")
        sound=[]
        for direction in ("right","left"):
            print(f"Stereo export {args.browser}: {direction}", flush=True)
            # Exercise the initial file first. Selecting the already-selected
            # option would discard a valid object URL and start decoding again.
            if direction == "left":
                previous = save.get_attribute("href")
                selector.scroll_into_view_if_needed()
                expect(selector).to_be_enabled()
                selector.select_option(value=direction)
                expect(save).not_to_have_attribute("href", previous)
            expect(selector).to_have_value(direction)
            expect(save).to_be_visible()
            assert save.get_attribute("href") == page.locator("audio").get_attribute("src")
            with page.expect_download() as downloaded:
                page.get_by_role("link",name="Stereo-WAV speichern").click()
            dst=Path(work)/(direction+".wav");downloaded.value.save_as(dst);sound.append(decode(dst))
        a,b=sound
        assert a[0]==pcm[0] and a[-1]==pcm[-1]
        assert all(abs((left**2+right**2)**0.5-abs(sample))<1 for sample,left,right in zip(pcm,a[::2],a[1::2]))
        source.set_input_files(dict(name="truncated.wav", mimeType="audio/wav",buffer=original.read_bytes()[:-2]))
        expect(save).to_have_count(0)
        assert page.locator("audio").get_attribute("src") is None
        assert a[0::2]==b[1::2] and a[1::2]==b[0::2]
        assert sum(abs(x) for x in a[:48000:2]) > 4*sum(abs(x) for x in a[1:48000:2])
        assert sum(abs(x) for x in a[-48000::2]) * 4 < sum(abs(x) for x in a[-47999::2])
        page.locator("#back").click();expect(page.locator("audio")).to_have_count(0)
        page.get_by_role("searchbox").fill("MusicHub")
        page.locator('[data-task="rights"]').click()
        expect(page.get_by_role("link",name="GEMA ↗")).to_have_attribute("href", "https://www.gema.de/de/hilfe/musikurheber/werke-repertoire/werke-anmelden")
        page.locator("#work-field-0").fill("Track <private>")
        page.locator("#work-kind").select_option("text")
        assert page.locator("#work-field-0").input_value()==""
        page.locator("#work-field-0").fill("Private notes")
        page.get_by_role("button",name="Meine Notizen prüfen").click()
        result=page.get_by_label("Deine Notizen")
        assert "Private notes" in result.input_value() and "Offen" in result.input_value()
        assert "Track <private>" not in result.input_value()
        page.locator("#work-kind").select_option("image")
        expect(page.get_by_role("link",name="VG Bild-Kunst ↗")).to_be_visible()
        page.locator("#work-kind").select_option("music")
        assert page.locator("#work-field-0").input_value()=="Track <private>"
        page.get_by_role("button",name="Dieses Blatt leeren").click()
        page.get_by_role("button",name="Löschen bestätigen").click()
        assert page.locator("#work-field-0").input_value()==""
        assert not page.evaluate("document.documentElement.scrollWidth > innerWidth")
        page.locator("#back").click()
        page.get_by_role("searchbox").fill("Downloads");page.locator('[data-task="shop"]').click()
        assert page.get_by_role("link",name="Digitalen Shop öffnen").get_attribute("href") == "https://echoelmusic.com/shop.html"
        assert not requests,requests
        print(args.browser,"verified five sources and invalid candidates, 8 s × 2 channels, reversed stereo samples, reduced motion, digital shop, zero outgoing HTTP")
        browser.close()


if __name__ == "__main__":
    main()
