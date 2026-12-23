"""Offline regression for the patched guest UI, Worker and SQLite schema from #680."""
from pathlib import Path
from base64 import b64encode, b64decode
import io, json, os, re, subprocess, wave
from playwright.sync_api import sync_playwright, expect

root = Path(__file__).resolve().parents[1]
origin = "https://studio.invalid"
wav_data = io.BytesIO()
with wave.open(wav_data, "wb") as w:
    w.setparams((2, 2, 48000, 0, 'NONE', 'not compressed'))
    w.writeframes(bytes(4800*4))
wav = wav_data.getvalue()

def worker():
    proc = subprocess.Popen(["node","browsercheck/guest-bridge.mjs"],cwd=root,
                       env={k:os.environ[k] for k in ("PATH","SystemRoot") if k in os.environ},
                       stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    print(b64encode(wav).decode(),file=proc.stdin,flush=True)
    return proc

def run(browser,locale,width):
    proc=worker()
    errors=[]
    context=browser.new_context(locale=locale,viewport={"width":width,"height":920},service_workers="block")
    context.set_default_timeout(10000)
    def rpc(data):
        print(json.dumps(data),file=proc.stdin,flush=True)
        return json.loads(proc.stdout.readline())
    def route_handler(route):
        req=route.request
        if req.url=="https://checkout.stripe.com/c/pay/fixture":
            assert "referer" not in req.headers
            return route.fulfill(status=200,content_type="text/plain",body="LOCAL TEST")
        if not req.url.startswith(origin+"/") or "?" in req.url:
            errors.append("Unexpected destination or URL parameters")
            return route.abort()
        options={"method":req.method,"headers":req.headers}
        if req.method=="POST":
            assert req.headers.get("origin")==origin
            options["body"]=req.post_data
        res=rpc({"url":req.url,"options":options})
        route.fulfill(status=res["status"],headers=res["headers"],body=b64decode(res["body"]))
    try:
        context.route("**/*",route_handler)
        page=context.new_page()
        page.on("pageerror",lambda exc:errors.append(str(exc)))
        page.goto(origin+"/guest/")
        loc=lambda s:page.locator("#"+s)
        de=locale.startswith("de")
        expect(loc("start")).to_have_text("Gastschlüssel erstellen" if de else "Create a guest key")
        loc("lang").click()
        expect(loc("start")).to_have_text("Create a guest key" if de else "Gastschlüssel erstellen")
        loc("lang").click()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        loc("start").click()
        expect(loc("pay")).to_be_hidden()
        with page.expect_download() as keyfile:
            loc("save").click()
        key=keyfile.value.path().read_bytes()
        assert re.fullmatch(b"[a-f0-9]{64}\\n",key)
        expect(loc("pay")).to_be_visible()
        expect(loc("pay")).to_be_disabled()
        loc("country").select_option("other")
        for name in ("licence","immediate","loss"):
            assert not loc(name).is_checked()
            loc(name).check()
        expect(loc("pay")).to_be_disabled()
        loc("country").select_option("DE")
        loc("loss").uncheck()
        expect(loc("pay")).to_be_disabled()
        loc("loss").check()
        expect(loc("pay")).to_be_enabled()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        loc("pay").click()
        expect(page.locator("body")).to_have_text("LOCAL TEST")
        page.goto(origin+"/guest/")
        expect(loc("status")).to_contain_text("Bestätigung steht aus" if de else "pending")
        expect(loc("file")).to_be_hidden()
        assert rpc({"event":"paid"})["status"]==200
        loc("check").click()
        expect(loc("file")).to_be_visible()
        with page.expect_download() as record:
            loc("receipt").click()
        raw=record.value.path().read_bytes()
        assert key.strip() not in raw
        proof=json.loads(raw)
        assert proof["simulation"] and proof["offer"]["amount"]==180
        assert proof["offer"]["accepted"]["loss"] is True
        assert proof["offer"]["terms"]["revision"]=="de-wav-test-1"
        with page.expect_download() as audio:
            loc("file").click()
        assert audio.value.path().read_bytes()==wav
        page.close()
        page=context.new_page()
        page.on("pageerror",lambda exc:errors.append(str(exc)))
        page.goto(origin+"/guest/")
        expect(loc("start")).to_be_visible()
        loc("input").set_input_files({"name":"test.txt","mimeType":"text/plain","buffer":key})
        expect(loc("file")).to_be_visible()
        expect(loc("pay")).to_be_hidden()
        assert rpc({"event":"refund"})["status"]==200
        loc("check").click()
        expect(loc("status")).to_contain_text("widerrufen" if de else "withdrawn")
        expect(loc("file")).to_be_hidden()
        assert not errors, errors
        print(f"PASS {locale} {width}px · Sprache, Schlüssel, ausstehend, Testbestätigung, WAV {len(wav)} Byte, neuer Tab, Erstattung")
    finally:
        context.close()
        proc.stdin.close()
        assert proc.wait(timeout=5)==0

with sync_playwright() as pw:
    browser=getattr(pw,os.environ.get("TEST_BROWSER","firefox")).launch(headless=True)
    try:
        for locale,width in [("de-DE",390),("en-GB",1120)]:
            run(browser,locale,width)
    finally:
        browser.close()
