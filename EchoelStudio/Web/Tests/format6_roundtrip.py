"""Edit a native format-5, spatial format-6 or expressive format-7 song offline and verify its exported package."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED
from playwright.sync_api import sync_playwright


def check(song, output, chromium):
    source = {p.relative_to(song).as_posix(): p.read_bytes() for p in song.rglob("*") if p.is_file()}
    original = json.loads(source["project.json"])
    version = original["formatVersion"]
    assert version in (5, 6, 7)
    if version == 6:
        assert any(t.get("spatialObject") for t in original["tracks"])
    if version == 7:
        assert any(note.get("pitchBends") for track in original["tracks"]
                   for clip in track["clips"] for note in clip["notes"])
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work)
        html = folder / "Browser-Studio.html"
        subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / "standalone.py"), str(html)], check=True)
        archive = folder / "Source.echoel.zip"
        def fixture(manifest):
            with ZipFile(archive, "w", ZIP_DEFLATED) as package:
                for path, data in source.items():
                    package.writestr(song.name + "/" + path, manifest if path == "project.json" else data)
        def pick(page, button):
            with page.expect_file_chooser() as chooser:
                page.locator(button).click()
            chooser.value.set_files(str(archive))
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(executable_path=chromium)
            context = browser.new_context(accept_downloads=True, offline=True)
            page = context.new_page()
            page.goto(html.as_uri())
            # The current editor must protect future files and refuse data mislabelled
            # with a version that could silently drop it on the next native save.
            rejected = [(8, "formats 1–7")]
            if version == 6:
                rejected.append((5, "format 6"))
            if version == 7:
                rejected.append((6, "format 7"))
            for wrong_version, error in rejected:
                fixture(json.dumps(dict(original, formatVersion=wrong_version)).encode())
                pick(page, "#open-zip")
                page.locator("#status[data-error=true]").filter(has_text=error).wait_for()
            fixture(source["project.json"])
            pick(page, "#open-zip")
            page.locator("#status").filter(has_text="Song opened").wait_for()
            page.locator("#name").fill("Browser round trip")
            with page.expect_download() as download:
                pick(page, "#export")
            download.value.save_as(output)
            engine = browser.version
            browser.close()
        with ZipFile(output) as exported:
            payload = {name.split("/",1)[1]: exported.read(name) for name in exported.namelist() if not name.endswith("/")}
        assert set(source) == set(payload)
        edited = original.copy()
        edited["name"] = "Browser round trip"
        assert json.loads(payload["project.json"]) == edited
        assert all(data == payload[path] for path, data in source.items() if path != "project.json")
        # Native encoder uses two-space-indented root keys. Check every byte outside the renamed scalar.
        old = b'\n  "name" : ' + json.dumps(original["name"], ensure_ascii=False).encode()
        assert source["project.json"].count(old) == 1
        assert source["project.json"].replace(old, b'\n  "name" : "Browser round trip"', 1) == payload["project.json"]
        assert all(data == (song / path).read_bytes() for path, data in source.items())
        print("Chromium", engine, "preserved native format", version, "and all package bytes outside the renamed scalar.",
              len(rejected), "incompatible format fixtures were refused.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("song", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--chromium", default=None)
    args = parser.parse_args()
    check(args.song.resolve(), args.output.resolve(), args.chromium)
