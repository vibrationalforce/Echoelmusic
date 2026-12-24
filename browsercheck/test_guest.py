"""Offline Playwright tests for the actual guest page, Worker and SQLite schema."""
from base64 import b64encode, b64decode
from collections import Counter
import io
import json
import os
from pathlib import Path
import re
import subprocess
import wave

from playwright.sync_api import sync_playwright, expect

root = Path(__file__).resolve().parents[1]
origin = "https://studio.invalid"
wav_data = io.BytesIO()
with wave.open(wav_data, "wb") as w:
    w.setparams((2, 2, 48000, 0, "NONE", "not compressed"))
    w.writeframes(bytes(4800*4))
wav = wav_data.getvalue()
boxes = ("licence", "immediate", "loss")


def worker():
    proc = subprocess.Popen(
        ["node", "browsercheck/guest-bridge.mjs"], cwd=root,
        env={k: os.environ[k] for k in ("PATH", "SystemRoot") if k in os.environ},
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    )
    print(b64encode(wav).decode(), file=proc.stdin, flush=True)
    return proc


def run(browser, locale, width):
    touch = width <= 390
    de = locale.startswith("de")
    context = browser.new_context(
        locale=locale, viewport={"width": width, "height": 844},
        has_touch=touch, is_mobile=touch and browser.browser_type.name != "firefox",
        service_workers="block",
    )
    context.set_default_timeout(10000)
    proc = worker()
    errors, downloads = [], []
    calls = Counter()
    failures = set()

    def rpc(data):
        print(json.dumps(data), file=proc.stdin, flush=True)
        return json.loads(proc.stdout.readline())

    def route_handler(route):
        req = route.request
        if req.url == "https://checkout.stripe.com/c/pay/fixture":
            assert req.method == "GET"
            assert not ({"referer", "authorization", "cookie"} & req.all_headers().keys())
            calls["redirect"] += 1
            return route.fulfill(status=200, content_type="text/plain", body="LOCAL TEST")
        if not req.url.startswith(origin+"/") or "?" in req.url:
            errors.append("Unexpected destination or URL parameters")
            return route.abort()
        options = {"method": req.method, "headers": req.headers}
        endpoint = req.url.rsplit("/", 1)[-1]
        if req.method == "POST":
            assert req.headers.get("origin") == origin
            calls[endpoint] += 1
            options["body"] = req.post_data
            if endpoint == "status" and "unavailable" in failures:
                failures.remove("unavailable")
                return route.fulfill(status=503, content_type="text/plain", body="Unavailable")
        res = rpc({"url": req.url, "options": options})
        body = b64decode(res["body"])
        if endpoint == "file" and "corrupt" in failures:
            failures.remove("corrupt")
            assert body == wav
            body = body[:-1] + bytes([body[-1] ^ 1])
        route.fulfill(status=res["status"], headers=res["headers"], body=body)

    def new_page():
        tab = context.new_page()
        tab.on("pageerror", lambda exc: errors.append(str(exc)))
        tab.on("download", lambda item: downloads.append(item.suggested_filename))
        tab.goto(origin+"/guest/")
        return tab

    def loc(name):
        return page.locator("#" + name)

    def activate(target):
        if touch:
            target.tap()
        else:
            target.click()

    def check_layout():
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        # A checkbox's label is the effective touch target.
        for control in page.locator("button:visible,select:visible,#terms label:visible").all():
            # Firefox's remote bounding box subtracts two rounded coordinates.
            size = control.evaluate("""node => {
                const {width, height} = node.getBoundingClientRect()
                return {width, height, tag:node.tagName, id:node.id}
            }""")
            assert min(size["width"], size["height"]) >= 44, size
        for control in page.locator("button:visible,select:visible,input:visible").all():
            expect(control).to_have_accessible_name(re.compile(r"\S"))

    def fresh_key():
        activate(loc("start"))
        expect(loc("save")).to_be_focused()
        expect(loc("pay")).to_be_hidden()
        with page.expect_download() as keyfile:
            activate(loc("save"))
        saved = keyfile.value.path().read_bytes()
        assert re.fullmatch(b"[a-f0-9]{64}\\n", saved)
        expect(loc("country")).to_be_focused()
        expect(loc("country")).to_have_value("")
        for name in boxes:
            expect(loc(name)).not_to_be_checked()
        expect(loc("pay")).to_be_visible()
        expect(loc("pay")).to_be_disabled()
        return saved

    def accept():
        loc("country").select_option("DE")
        for name in boxes:
            expect(loc("pay")).to_be_disabled()
            expect(loc(name)).not_to_be_checked()
            activate(loc(name+"Text"))
            expect(loc(name)).to_be_checked()
        expect(loc("pay")).to_be_enabled()

    def import_key(data):
        loc("input").set_input_files({"name": "test.txt", "mimeType": "text/plain", "buffer": data})

    try:
        context.route("**/*", route_handler)
        page = new_page()
        expect(loc("start")).to_have_text("Gastschlüssel erstellen" if de else "Create a guest key")
        expect(page.get_by_role("status")).to_have_attribute("aria-atomic", "true")
        expect(page.locator("html")).to_have_attribute("lang", "de" if de else "en")
        activate(loc("lang"))
        expect(loc("start")).to_have_text("Create a guest key" if de else "Gastschlüssel erstellen")
        activate(loc("lang"))
        check_layout()

        original = fresh_key()
        check_layout()
        accept()
        page.once("dialog", lambda dialog: dialog.dismiss())
        activate(loc("forget"))
        expect(loc("pay")).to_be_enabled()
        page.once("dialog", lambda dialog: dialog.accept())
        activate(loc("forget"))
        expect(loc("start")).to_be_focused()
        key = fresh_key()
        assert key != original
        accept()
        loc("country").select_option("other")
        expect(loc("pay")).to_be_disabled()
        for name in boxes:
            expect(loc(name)).not_to_be_checked()
            loc(name).check()
        expect(loc("pay")).to_be_disabled()
        accept()
        for name in boxes:
            loc(name).uncheck()
            expect(loc("pay")).to_be_disabled()
            loc(name).check()
            expect(loc("pay")).to_be_enabled()
        assert not calls["checkout"]
        check_layout()
        activate(loc("pay"))
        expect(page.locator("body")).to_have_text("LOCAL TEST")
        page.goto(origin+"/guest/")
        expect(loc("status")).to_contain_text("Bestätigung steht aus" if de else "pending")
        expect(loc("file")).to_be_hidden()
        expect(loc("pay")).to_be_disabled()
        assert rpc({"event": "paid"})["status"] == 200
        failures.add("unavailable")
        activate(loc("check"))
        expect(loc("status")).to_contain_text("Keine Bestätigung" if de else "Could not confirm")
        expect(loc("file")).to_be_hidden()
        expect(loc("pay")).to_be_hidden()
        activate(loc("check"))
        expect(loc("file")).to_be_visible()
        with page.expect_download() as record:
            activate(loc("receipt"))
        raw = record.value.path().read_bytes()
        assert key.strip() not in raw and original.strip() not in raw
        proof = json.loads(raw)
        assert proof["simulation"] and proof["offer"]["amount"] == 180
        assert proof["offer"]["accepted"]["loss"] is True
        assert proof["offer"]["terms"]["revision"] == "de-wav-test-1"
        failures.add("corrupt")
        before = len(downloads)
        activate(loc("file"))
        expect(loc("status")).to_contain_text("Dateiprüfung fehlgeschlagen" if de else "File could not be verified")
        assert len(downloads) == before
        with page.expect_download() as audio:
            activate(loc("file"))
        assert audio.value.path().read_bytes() == wav
        assert len(downloads) == before + 1 and not failures
        page.close()

        page = new_page()
        expect(loc("start")).to_be_visible()
        for bad in (b"not a key", key + b" " * 32):
            prior = calls.copy()
            import_key(bad)
            expect(loc("status")).to_have_text("Ungültige Schlüsseldatei." if de else "Invalid key file.")
            expect(loc("pay")).to_be_hidden()
            assert calls == prior
        import_key(key)
        expect(loc("file")).to_be_visible()
        expect(loc("pay")).to_be_hidden()
        check_layout()
        # A refund can occur after the last status update but before the tap.
        assert rpc({"event": "refund"})["status"] == 200
        before = len(downloads)
        activate(loc("file"))
        expect(loc("status")).to_contain_text("widerrufen" if de else "withdrawn")
        for name in ("receipt", "file", "pay"):
            expect(loc(name)).to_be_hidden()
        assert len(downloads) == before
        assert calls["checkout"] == calls["redirect"] == 1
        assert calls["file"] == 2  # corrupt fixture and one successful retry
        assert not errors, errors
        print(f"PASS {locale} {width}px · touch={touch} · controls, consent reset, one checkout, 503 recovery, integrity, WAV {len(wav)} bytes, import, refund")
    finally:
        context.close()
        proc.stdin.close()
        assert proc.wait(timeout=5) == 0


with sync_playwright() as pw:
    browser = getattr(pw, os.environ.get("TEST_BROWSER", "firefox")).launch(headless=True)
    try:
        for locale, width in [("de-DE", 320), ("de-DE", 390), ("en-GB", 1120)]:
            run(browser, locale, width)
    finally:
        browser.close()
