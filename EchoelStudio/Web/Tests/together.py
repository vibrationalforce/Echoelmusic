"""Portable offline and paired score acceptance. A test bus is not a WAN test."""
import argparse
import asyncio
import io
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import wave
import zipfile

from playwright.async_api import async_playwright


def source():
    stream = io.BytesIO()
    with wave.open(stream, 'wb') as audio:
        audio.setparams((2, 2, 48000, 0, 'NONE', ''))
        pcm = b''.join(struct.pack('<hh', round(12000*math.sin(2*math.pi*i/120)), -3100) for i in range(24000))
        audio.writeframes(pcm)
    raw = bytearray(stream.getvalue())
    raw += b"JUNK" + struct.pack("<I", 8) + b"PRIVATE!"
    struct.pack_into("<I", raw, 4, len(raw)-8)
    return bytes(raw), pcm


async def save(page, selector, target):
    async with page.expect_download(timeout=10000) as saving:
        await page.click(selector)
    await (await saving.value).save_as(target)


async def select(page, step):
    await page.locator('#steps button').nth(step-1).click()


async def wait(page, selector, text):
    await page.wait_for_function(
        "([id,part])=> document.querySelector(id).textContent.includes(part)",
        arg=[selector,text], timeout=10000)


async def render(page):
    raw, _ = source()
    await page.set_input_files('#wav', dict(name='PRIVATE.wav', mimeType='audio/wav', buffer=raw))
    await wait(page, '#sound-note', '48000 Hz')


def inspect_revision(path):
    # The rendered WAV can sound right even when the underlying editable notes moved.
    revision = json.loads(path.read_text())
    assert revision['bpm'] == 150
    cells = revision['state']['cells']
    assert set(cells) == {'0', '127'}, cells
    for index, pitches in [('0', [60, 64]), ('127', [36])]:
        assert [entry[2] for entry in cells[index]] == [pitches], cells[index]


def inspect(path):
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None
        assert sorted(z.namelist()) == ['Together.echoel/Media/Lead.wav','Together.echoel/project.json']
        data = json.loads(z.read('Together.echoel/project.json'))
        assert data['tempo']==150 and len(data['tracks'])==3 and 'bodyTakes' not in data
        lead, frozen, bass = data['tracks']
        assert lead['mixer']['isMuted'] and not frozen['mixer']['isMuted']
        for track, expected in [(lead, [(60, 0, 216), (64, 0, 216)]), (bass, [(36, 15120, 216)])]:
            clip, = track['clips']
            placement, = track['placements']
            assert placement['clip'] == clip['id'] and placement['start'] == 0
            assert clip['length'] == 15360
            actual = [(n['pitch'], n['start'], n['length']) for n in clip['notes']]
            assert actual == expected, actual
        assert frozen['regions'][0]['start'] == 0 and frozen['regions'][0]['offset'] == 0
        assert frozen['regions'][0]['media']==data['media'][0]['id']
        raw = z.read('Together.echoel/Media/Lead.wav')
        assert b'PRIVATE!' not in raw
        with wave.open(io.BytesIO(raw)) as audio:
            assert audio.getnchannels()==2 and audio.getframerate()==48000
            assert audio.readframes(24000)==source()[1]
        assert 'PRIVATE' not in json.dumps(data)
        return data


def native_fixture(bits, folder):
    if folder:
        raw = (folder/f'native-{bits}.wav').read_bytes()
    else:
        fmt = 3 if bits==32 else 1
        alignment = bits//4
        header = struct.pack('<HHIIHH',fmt,2,48000,48000*alignment,alignment,bits)
        if fmt==3:
            frame = struct.pack('<ff',0.5,-0.25)
            pcm = struct.pack('<ff',1.25,-0.25)+frame*23999
        else:
            width = bits//8
            pcm = ((1<<(bits-2)).to_bytes(width,'little')+
                   (-(1<<(bits-3))).to_bytes(width,'little',signed=True))*24000
        content = b'WAVEfmt '+struct.pack('<I',len(header))+header+b'data'+struct.pack('<I',len(pcm))+pcm
        content += b'JUNK'+struct.pack('<I',8)+b'PRIVATE!'
        raw = b'RIFF'+struct.pack('<I',len(content))+content
    assert b'PRIVATE' in raw
    position = raw.index(b'data')+8
    length = struct.unpack_from('<I',raw,position-4)[0]
    return raw,raw[position:position+length]


async def high_resolution(host, guest, directory, folder):
    for bits in (16,24,32):
        raw,pcm = native_fixture(bits,folder)
        await host.set_input_files('#wav',dict(name='test.wav',mimeType='audio/wav',buffer=raw))
        await wait(host,'#sound-note',f'{bits} bit')
        await host.click('#send-wav')
        await guest.click('#accept-wav')
        await wait(guest,'#sound-note',f'{bits} bit')
        await wait(host,'#score-note','verified')
        await save(guest,'#export-score',directory/'exact.zip')
        with zipfile.ZipFile(directory/'exact.zip') as archive:
            audio = archive.read('Together.echoel/Media/Lead.wav')
            assert b'PRIVATE' not in audio
            assert struct.unpack_from('<H',audio,34)[0]==bits
            assert audio[audio.index(b'data')+8:]==pcm
        await save(guest,'#bounce',directory/'check.wav')
        with wave.open(str(directory/'check.wav')) as audio:
            audio.setpos(800)
            stereo = list(struct.iter_unpack('<hh',audio.readframes(400)))
            expected = 0.38*32768/(1.25 if bits==32 else 1)
            assert abs(max(left for left,right in stereo)-0.50*expected)<3
            assert abs(min(right for left,right in stereo)+0.25*expected)<3
        if bits==32:
            await save(guest,'#save-float',directory/'mix-float.wav')
            mix = (directory/'mix-float.wav').read_bytes()
            assert struct.unpack_from('<HHI',mix,20) == (3,2,48000)
            assert struct.unpack_from('<H',mix,34)[0] == 32
            left,right = struct.unpack_from('<ff',mix,mix.index(b'data')+8+800*8)
            assert abs(left-0.50*0.38)<1e-6 and abs(right+0.25*0.38)<1e-6
            damaged = bytearray(raw)
            struct.pack_into('<f',damaged,raw.index(b'data')+8,float('nan'))
            await host.set_input_files('#wav',dict(name='bad.wav',mimeType='audio/wav',buffer=bytes(damaged)))
            await wait(host,'#score-note','PCM16')
            await wait(host,'#sound-note','32 bit')
    print("PCM16, PCM24, float32 · exact audio, no markers, preview levels and NaN refusal passed",
          "with native files" if folder else "with independent fixtures",flush=True)


async def paired(host, guest, directory, simulated=False, native=None):
    for page in [host,guest]:
        await wait(page,'#sync-mode','notes private')
    await select(host,1)
    await guest.select_option('#pitch','64')
    await select(guest,1)
    await guest.select_option('#lane','1')
    await guest.select_option('#bar',label='4')
    assert await guest.locator('#bar').input_value() == '3'
    await select(guest,16)
    await host.click('#share-score')
    await wait(guest,'#score-note','wants to merge')
    assert await host.locator('#review-count').inner_text()=='1 active steps · four bars'
    assert await guest.locator('#review-count').inner_text()=='2 active steps · four bars'
    await guest.click('#share-score')
    for page in [host,guest]:
        await wait(page,'#review-count','review')
        assert await page.is_disabled('#export-score')
    await host.get_by_text('Keep chord',exact=False).click()
    await wait(guest,'#review-count','2 active')
    await guest.select_option('#lane','0')
    await guest.select_option('#bar','0')
    await wait(guest,'#steps','C4 + E4')
    # A previous action cannot undo a collaborator's new choice.
    await host.click('#undo-score')
    await wait(host,'#score-note','newer edit')
    await render(host)
    await host.click('#send-wav')
    await guest.wait_for_selector('#decline-wav')
    assert not await guest.is_enabled('#clear-wav')
    await guest.click('#decline-wav')
    await wait(host,'#score-note','declined')
    await host.click('#send-wav')
    await guest.click('#accept-wav')
    await wait(host,'#score-note','verified')
    await wait(guest,'#sound-note','48000 Hz')
    await save(guest,'#save-score',directory/'resolved.json')
    inspect_revision(directory/'resolved.json')
    await save(guest,'#export-score',directory/'shared.zip')
    inspect(directory/'shared.zip')
    await save(guest,'#bounce',directory/'mix.wav')
    with wave.open(str(directory/'mix.wav')) as audio:
        assert audio.getnframes()==307200 and audio.getnchannels()==2 and audio.getframerate()==48000
        samples = list(struct.iter_unpack('<hh', audio.readframes(307200)))
        assert max(abs(left) for left,right in samples[1000:24000])>3000
        assert all(left==right==0 for left,right in samples[25000:302300])
        assert max(abs(right) for left,right in samples[302400:])>1500
        print("Stereo output verified: 307200 frames, separate render and step 64, silence between")

    if simulated:
        assert await host.evaluate("sent.map(m=>JSON.parse(m).type).filter(x=>x==='pcm').length===12")
    await high_resolution(host,guest,directory,native)
    await select(guest,3)
    for page in [host,guest]:
        await wait(page,'#sound-note','Local synth')
    await host.click('#share-score')
    await wait(guest,'#sync-mode','Private')
    await select(guest,4)
    if simulated:
        assert await host.evaluate("sent.every(m=>m.length<=15500&&!m.includes('PRIVATE'))")
        assert await host.evaluate("JSON.parse(sent[0]).type==='ready'")
    assert await host.locator('#steps button').nth(3).get_attribute('aria-pressed')=='false'
    print("Paired notes, both consents, chord resolution, PCM byte match, render expiry, stop passed",
          "· test bus" if simulated else "· WebRTC", flush=True)


# Install a deterministic in-memory transport at the public channel boundary.
# No fake microphone, STUN, timing or WebRTC claims. Real peer tests use world_jam.py.
BUS = """
() => {
  window.sent=[];
  const channel=window.bus={readyState:"open",bufferedAmount:0,
    send(raw){sent.push(raw); toPeer(raw);},
    close(){this.readyState='closed';toPeer(null);}
  };
  // Expose the private UI instance solely via the injected test hook.
  testStudio.attach(channel);
}
"""


async def test(args, folder):
    html = folder/'Together.html'
    subprocess.run([sys.executable,Path(__file__).resolve().parents[1]/'WorldJam/standalone.py',html],check=True)
    source_text = html.read_text()
    assert '<script src' not in source_text and 'const studio = studioTogether(' in source_text
    bus = folder/'bus.html'
    bus.write_text(source_text.replace('const studio = studioTogether(', 'const studio = window.testStudio = studioTogether('))
    errors = []
    async with async_playwright() as pw:
        browser = await getattr(pw,args.browser).launch(executable_path=args.chromium if args.browser=='chromium' else None)
        try:
            async def visit(path):
                page = await browser.new_page(viewport={'width':320,'height':750})
                page.on('pageerror',lambda e: errors.append(str(e)))
                page.set_default_timeout(10000)
                await page.goto(path.as_uri())
                assert await page.evaluate('document.documentElement.scrollWidth<=innerWidth')
                assert await page.evaluate("Array.from(document.querySelectorAll('#steps button')).every(b=>b.offsetWidth>=48 && b.offsetHeight>=48 && b.ariaLabel)")
                return page
            a = await visit(html)
            await a.locator('#steps button').first.focus()
            await a.keyboard.press('Space')
            await a.select_option('#pitch','62')
            await select(a,1)
            await a.click('#undo-score')
            await wait(a,'#steps','C4')
            await save(a,'#save-score',folder/'first.json')
            await a.click('#undo-score')
            await wait(a,'#review-count','0 active')
            await a.set_input_files('#load-score',folder/'first.json')
            await wait(a,'#score-note','merged locally')
            await wait(a,'#review-count','0 active')
            b = await visit(html)
            await b.set_input_files('#load-score',folder/'first.json')
            await wait(b,'#steps','C4')
            await b.set_input_files('#wav',dict(name='bad.wav',mimeType='audio/wav',buffer=b'bad'))
            await wait(b,'#score-note','PCM16')
            await render(b)
            if not args.offline_render_only:
                await b.evaluate("""() => {
                  const start=AudioBufferSourceNode.prototype.start;
                  window.observed=[];
                  AudioBufferSourceNode.prototype.start=function(...args){
                    observed.push([this.buffer.sampleRate,this.buffer.length,this.buffer.getChannelData(1)[20]]);
                    return start.apply(this,args);
                  };
                }""")
                await b.click('#run-score')
                await b.wait_for_function('observed.length>0')
                assert await b.evaluate('observed[0][0]===48000 && observed[0][1]===24000 && observed[0][2]===-3100/32768')
                await b.click('#run-score')
            await b.fill('#tempo','125')
            await wait(b,'#sound-note','Local synth')
            await a.close()
            await b.close()
            host,guest = await visit(bus),await visit(bus)
            queues = [asyncio.Queue(),asyncio.Queue()]
            async def forward(q,other):
                while True:
                    raw = await q.get()
                    await other.evaluate("""raw=>{ if(bus.readyState==='open') {
                      if(raw===null) {bus.readyState='closed';bus.onclose();}
                      else bus.onmessage({data:raw}); }}""",raw)
            tasks = []
            for local,other,q in [(host,guest,queues[0]),(guest,host,queues[1])]:
                await local.expose_function('toPeer',q.put_nowait)
                await local.evaluate(BUS)
                tasks.append(asyncio.create_task(forward(q,other)))
            try:
                await paired(host,guest,folder,True,args.native)
            finally:
                for t in tasks:
                    if t.done(): t.result()
                    t.cancel()
                await asyncio.gather(*tasks,return_exceptions=True)
            assert not errors,errors
            print(args.browser,browser.version,'320 px · save, reopen, undo, WAV and ZIP passed', 'offline rendering only' if args.offline_render_only else 'with play gesture')
        finally:
            await browser.close()


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--browser',choices=['chromium','firefox','webkit'],default='chromium')
    parser.add_argument('--chromium')
    parser.add_argument('--offline-render-only',action='store_true',help='For headless systems without an audio device')
    parser.add_argument('--native',type=Path,help='Directory produced by WriteJamRenders.swift')
    parser.add_argument('--output',type=Path)
    opts=parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        asyncio.run(test(opts,Path(work)))
        if opts.output: opts.output.write_bytes((Path(work)/'shared.zip').read_bytes())
