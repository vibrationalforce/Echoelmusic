"""Rehearse every destination and verify the monitor, playback and cross-browser viewing list.
Requires Playwright and ffmpeg. Provider frames are intercepted. No real account or broadcast.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile
from urllib.parse import urlsplit, parse_qs

from playwright.sync_api import expect, sync_playwright


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", choices=["chromium", "firefox", "webkit"], required=True)
    parser.add_argument("--executable")
    args = parser.parse_args()
    web = Path(__file__).resolve().parents[1]
    assert (web / "StreamMonitor.html").read_bytes() == (web.parents[1] / "docs/live/index.html").read_bytes()
    core = (web.parent / "Core/Sources/EchoelCore/Streaming.swift").read_text()
    titles = core.split("public enum StreamPlatform:", 1)[1].split("public var transport:", 1)[0]
    native = {s for s in re.findall(r'case \.\w+: "([^"]+)"', titles) if "(removed)" not in s}
    with tempfile.TemporaryDirectory() as td, sync_playwright() as pw:
        directory = Path(td)
        movie = directory / ("rehearsal.mp4" if args.browser == "webkit" else "rehearsal.webm")
        codec = "libx264" if movie.suffix == ".mp4" else "libvpx"
        subprocess.run(["ffmpeg","-v","error","-f","lavfi","-i","testsrc2=size=128x96:rate=10","-t","1","-an","-c:v",codec,str(movie)],check=True)
        browser = getattr(pw, args.browser).launch(executable_path=args.executable)
        ctx = browser.new_context(viewport={"width":1280,"height":700}, service_workers="block")
        requests = []
        def intercept(route):
            url = urlsplit(route.request.url)
            if url.hostname == "studio.test" and url.path in ["/StreamMonitor.html","/CreatorRehearsal.html"]:
                route.fulfill(path=web / url.path[1:])
            else:
                requests.append(route.request.url)
                route.fulfill(status=200,content_type="text/html",body="<p>Simulated provider player</p>")
        ctx.route(re.compile("^https?://"),intercept)
        page = ctx.new_page()
        page.goto("https://studio.test/CreatorRehearsal.html")
        options = page.locator("#platform option").all_text_contents()
        assert set(options) == native and len(options) == len(native)
        for platform in options:
            for mode in ["denied","new","existing"]:
                page.locator("#platform").select_option(label=platform)
                page.locator("#account").select_option(mode)
                page.get_by_role("button", name="Prepare with EchoelAI").click()
                if mode == "denied":
                    expect(page.locator("output")).to_contain_text("refused")
                    expect(page.locator("#start")).to_be_hidden()
                    continue
                expect(page.locator("#draft")).to_contain_text(platform)
                page.locator("#start").press("Enter")
                expect(page.locator("output")).to_contain_text("No signal")
                page.locator("#end").press("Enter")
                expect(page.locator("output")).to_have_text("Rehearsal ended.")
                page.locator("#reset").press("Enter")
        assert not requests,requests
        page.goto("https://studio.test/StreamMonitor.html")
        def add(url):
            page.locator("#address").fill(url);page.get_by_role("button", name="Add stream").click()
        add("https://www.youtube.com/watch?v=abcdefghijk&tracking=discard")
        add("https://twitch.tv/echodemo")
        add("https://youtu.be/abcdefghijk")
        expect(page.get_by_role("article")).to_have_count(2)
        assert not requests
        for bad in ["https://unknown.example/abc","https://www.youtube.com.evil.example/watch?v=abcdefghijk","https://youtu.be:9000/abcdefghijk"]:
            add(bad);expect(page.get_by_role("article")).to_have_count(2)
        for provider in ["YouTube","Twitch"]:
            page.get_by_role("button", name="Load "+provider+" player").click()
            expect(page.frame_locator("iframe").first.get_by_text("Simulated provider player")).to_be_visible()
            frame_url = page.locator("iframe").get_attribute("src")
            if provider=="Twitch": assert parse_qs(urlsplit(frame_url).query)["parent"] == ["studio.test"]
            page.get_by_role("button",name="Unload player").click()
        page.locator("summary").click()
        page.locator("#media").set_input_files(movie)
        video=page.locator("video")
        video.scroll_into_view_if_needed()
        expect(video).to_have_js_property("videoWidth", 128, timeout=10000)
        # Decode and sample two independent frames, including on hosts without a video clock.
        pixels = []
        for position in [0.2,0.7]:
            pixels.append(video.evaluate("""async (v,t)=>{
                await new Promise((resolve,reject)=>{
                    const timer=setTimeout(()=>reject(new Error('Video seek timed out')),5000);
                    v.addEventListener('seeked',()=>{clearTimeout(timer);resolve();},{once:true});v.currentTime=t;
                });
                const canvas=document.createElement('canvas');canvas.width=32;canvas.height=24;
                const c=canvas.getContext('2d');c.drawImage(v,0,0,32,24);return Array.from(c.getImageData(0,0,32,24).data);
            }""",position))
        assert pixels[0]!=pixels[1] and len(set(pixels[0]))>16
        if args.browser != "webkit":
            video.evaluate("v=>{v.play();}")
            expect(video).to_have_js_property("ended", True, timeout=12000)
        with page.expect_download() as save:
            page.locator("#export").click()
        path=directory / "list.json";save.value.save_as(path)
        doc=json.loads(path.read_text())
        assert doc == {"format":"echoel-viewing-list-1","links":["https://www.youtube.com/watch?v=abcdefghijk","https://www.twitch.tv/echodemo"]}
        viewer=ctx.new_page()
        viewer.goto("https://studio.test/StreamMonitor.html");viewer.locator("summary").click()
        viewer.locator("#import").set_input_files(path);expect(viewer.locator("article")).to_have_count(2)
        invalid={**doc,"links":["https://twitch.tv/another","https://unknown.example/"]}
        viewer.locator("#import").set_input_files({"name":"invalid.json","mimeType":"application/json","buffer":json.dumps(invalid).encode()})
        expect(viewer.locator("#notice")).to_contain_text("could not be opened")
        expect(viewer.locator("article")).to_have_count(2)
        viewer.set_viewport_size({"width":320,"height":580});viewer.get_by_role("button",name="Load Twitch player").click()
        expect(viewer.locator("#notice")).to_contain_text("wider panel")
        assert viewer.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert len(requests)==2,requests
        print(f"{args.browser}: {len(options)*3} channel workflows, local video decoded, two simulated embeds, clean viewing list reopened in a second window.")
        browser.close()


if __name__ == "__main__":
    main()
