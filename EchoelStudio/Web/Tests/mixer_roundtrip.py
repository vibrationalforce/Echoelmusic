"""Exercise the offline mixer with an isolated browser and an optional native .echoel song."""
import argparse
import copy
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from playwright.sync_api import expect, sync_playwright


def sample_files():
    track = dict(id="t1", kind="audio", name="Keys", mixer=dict(volumeDB=0, pan=0, isMuted=False, isSoloed=False))
    project = dict(formatVersion=5, name="Session", tempo=120, tracks=[track], media=[])
    project["remainingData"] = {"integer": 12345678901234567890}
    return {"project.json": json.dumps(project, indent=2).encode(), "Media/take.bin": bytes(range(256))}


def archive(path, root, files):
    with ZipFile(path, "w") as package:
        for name, data in files.items():
            package.writestr(root + "/" + name, data)


def read_package(path):
    with ZipFile(path) as package:
        return {name.split("/", 1)[1]: package.read(name) for name in package.namelist() if not name.endswith("/")}


def choose(page, selector, path):
    with page.expect_file_chooser() as event:
        page.locator(selector).click()
    event.value.set_files(str(path))


def check_touch_layout(page):
    page.set_viewport_size({"width": 320, "height": 680})
    for scale in ("106.25%", "212.5%"):
        page.locator("html").evaluate("(el, size) => el.style.fontSize = size", scale)
        targets = page.locator("button:visible, input:visible:not([type=checkbox]), .track-toggles label")
        for target in targets.all():
            box = target.bounding_box()
            assert box and box["width"] >= 44 and box["height"] >= 44, (scale, box)
            assert box["x"] >= 0 and box["x"] + box["width"] <= 320.5, (scale, box)
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), scale
    # Keep the larger setting for the edit, export and reopen below.


def test_mixer(args, folder):
    song = args.song
    files = {p.relative_to(song).as_posix(): p.read_bytes() for p in song.rglob("*") if p.is_file()} if song else sample_files()
    original = json.loads(files["project.json"])
    expected = copy.deepcopy(original)
    index = next(i for i, t in enumerate(original["tracks"]) if t["kind"] != "video" and
                 all(k in t.get("mixer", {}) for k in ("pan", "isMuted", "isSoloed")))
    values = expected["tracks"][index]["mixer"]
    values.update(pan=-0.625 if values["pan"] != -0.625 else 0.5,
                  isMuted=not values["isMuted"], isSoloed=not values["isSoloed"])
    source = folder / "source.zip"
    root = song.name if song else "Session.echoel"
    archive(source, root, files)
    html = folder / "Studio.html"
    subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / "standalone.py"), str(html)], check=True)
    output = args.output or folder / "edited.zip"
    with sync_playwright() as playwright:
        browser = getattr(playwright, args.browser).launch(executable_path=args.executable)
        context = browser.new_context(accept_downloads=True, offline=args.browser != "webkit", viewport={"width": 375, "height": 812})
        remote_requests = []
        def refuse_remote(route):
            remote_requests.append(route.request.url)
            route.abort()
        context.route(re.compile("^https?://"), refuse_remote)
        page = context.new_page()
        # WebKit emulates offline by rejecting local files as well. In that
        # engine, enforce network isolation with the request guard above.
        page.goto(html.as_uri())
        # Some browsers return ordinary files from a folder input with no relative path.
        page.locator("#folder").evaluate("""field => {
            const files = new DataTransfer();
            files.items.add(new File(["{}"], "project.json"));
            field.files = files.files;
            field.dispatchEvent(new Event('change'));
        }""")
        expect(page.locator("#status")).to_contain_text("Open ZIP", timeout=2000)
        expect(page.locator("#editor")).to_be_hidden()
        page.add_init_script("""Object.defineProperty(window, 'showDirectoryPicker', {value: undefined});
                                delete HTMLInputElement.prototype.webkitdirectory;""")
        page.reload()
        expect(page.locator("#open-folder")).to_be_hidden()
        expect(page.locator("#open-zip")).to_be_enabled()
        choose(page, "#open-zip", source)
        expect(page.locator("#status")).to_have_text("Song opened.")
        pan = page.get_by_role("spinbutton", name=f"Track {index + 1} pan", exact=True)
        mute = page.get_by_role("checkbox", name=f"Track {index + 1} mute", exact=True)
        solo = page.get_by_role("checkbox", name=f"Track {index + 1} solo", exact=True)
        save = page.locator("#export")
        expect(save).to_be_disabled()
        check_touch_layout(page)
        mute.click()
        expect(save).to_be_enabled()
        page.locator("#revert").click()
        expect(save).to_be_disabled()
        pan.fill("1.25")
        assert not pan.evaluate("e => e.checkValidity()")
        pan.fill(str(values["pan"]))
        mute.set_checked(values["isMuted"])
        solo.set_checked(values["isSoloed"])
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        changed_source = folder / "changed.zip"
        archive(changed_source, root, {**files, "additional-media.bin": b"new take"})
        choose(page, "#export", changed_source)
        expect(page.locator("#status")).to_contain_text("Source conflict")
        expect(save).to_be_enabled()
        with page.expect_download() as download:
            choose(page, "#export", source)
        download.value.save_as(output)
        expect(save).to_be_disabled()
        assert read_package(source) == files
        result = read_package(output)
        assert result.keys() == files.keys()
        assert {k: v for k, v in files.items() if k != "project.json"} == {k: v for k, v in result.items() if k != "project.json"}
        assert json.loads(result["project.json"]) == expected
        choose(page, "#open-zip", output)
        expect(pan).to_have_value(str(values["pan"]))
        assert mute.is_checked() == values["isMuted"] and solo.is_checked() == values["isSoloed"]
        expect(save).to_be_disabled()
        # Reset the three new fields and verify that this second export reproduces the original fixture.
        old = original["tracks"][index]["mixer"]
        pan.fill(str(old["pan"]))
        mute.set_checked(old["isMuted"])
        solo.set_checked(old["isSoloed"])
        with page.expect_download() as reset:
            choose(page, "#export", output)
        restored = folder / "restored.zip"
        reset.value.save_as(restored)
        assert json.loads(read_package(restored)["project.json"]) == original
        assert not remote_requests, remote_requests
        print(args.browser, browser.version, "format", original["formatVersion"], "mixer edit, conflict, reopen and reset passed")
        browser.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", choices=("chromium", "firefox", "webkit"), default="chromium")
    parser.add_argument("--executable")
    parser.add_argument("--song", type=Path)
    parser.add_argument("--output", type=Path)
    with tempfile.TemporaryDirectory() as directory:
        test_mixer(parser.parse_args(), Path(directory))
