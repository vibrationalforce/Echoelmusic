from pathlib import Path
import io, wave, struct, math, sys, tempfile, time
import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright
base=Path(__file__).resolve().parent
shader=(base/'Echoel-Resonanzfeld.fs').read_text()
pagefile=base/'Resonanzfeld.html'
from json import loads
meta=loads(shader[2:shader.index('*/')]); assert meta['ISFVSN']=='2' and meta['INPUTS'][0]['TYPE']=='audioFFT' and shader in pagefile.read_text()
def pixels(page):
    return np.array(Image.open(io.BytesIO(page.locator("canvas").screenshot())).convert('RGB')).astype('int16')
def difference(a,b):
    return float(np.abs(a-b).mean())
def play_until(page, threshold):
    deadline=time.monotonic()+8
    while page.locator('#audio').evaluate('(p)=>p.currentTime') <= threshold:
        assert time.monotonic()<deadline, "audio clock did not advance"
        time.sleep(0.06)
with tempfile.TemporaryDirectory() as td, sync_playwright() as pw:
    path=Path(td)/'Testton.wav'
    with wave.open(str(path),'wb') as w:
        w.setparams((1,2,48000,0,'NONE','raw'))
        tone=b''.join(struct.pack('<h',round(25000*math.sin(2*math.pi*220*i/48000))) for i in range(48000))
        w.writeframes(tone*12)
    opts={'executable_path':sys.argv[1] if len(sys.argv)>1 else '/usr/bin/chromium','args':['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader','--autoplay-policy=no-user-gesture-required']}
    b=pw.chromium.launch(**opts)
    page=b.new_page(viewport={'width':880,'height':750},reduced_motion='reduce')
    errors=[]; extern=[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('request',lambda r:extern.append(r.url) if r.url.startswith(('http:','https:','wss:','ws:')) else None)
    page.goto(pagefile.as_uri());assert page.locator('#still').is_checked();assert page.locator('#status').inner_text()=='Bereit.'
    a=pixels(page);assert a.std()>4
    page.locator('#track').set_input_files(path);page.evaluate("document.getElementById('audio').play()")
    play_until(page,.3)
    assert difference(a,pixels(page))==0
    page.get_by_label('Ruhiges Bild ohne Audiobewegung').uncheck()
    play_until(page,.9)
    changes=difference(a,pixels(page));assert changes>4,changes
    page.get_by_label('Ruhiges Bild ohne Audiobewegung').check()
    assert difference(a,pixels(page))==0
    page.get_by_label('Drehung').focus();page.keyboard.press('ArrowRight');assert page.locator('#angle').inner_text()=='1°'; assert difference(a,pixels(page))>0.5
    page.set_viewport_size({'width':320,'height':700})
    assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
    assert not errors and not extern,(errors,extern)
    b.close()
    print(f'PASS. ISF 2 metadata, identical shader in WebGL, audible source played, mean RGB change {changes:.2f}/255, still mode byte-identical, keyboard, 320px layout, no outbound requests.')
