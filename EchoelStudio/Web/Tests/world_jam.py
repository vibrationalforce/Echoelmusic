"""Play the portable World Jam in two Chromium processes. No external discovery service."""
import argparse
import asyncio
import json
import math
import struct
import wave
from pathlib import Path
import subprocess
import sys
import tempfile

from playwright.async_api import TimeoutError as PlaywrightTimeout, async_playwright
from together import paired

# Tap the actual Web Audio output and timestamp non-silent samples against the
# host's wall clock. The pass-through preserves the application's normal graph.
PROBE = """
(() => {
  const rtc = window.RTCPeerConnection;
  window.pcs = [];
  window.RTCPeerConnection = class extends rtc {
    constructor(...args) { super(...args); pcs.push(this); }
  };
  window.sounding = [];
  const connect = AudioNode.prototype.connect;
  const taps = new WeakMap();
  AudioNode.prototype.connect = function(target, ...args) {
    if (target === this.context.destination) {
      let analyser = taps.get(this.context);
      if (!analyser) {
        analyser = this.context.createAnalyser();
        analyser.fftSize = 256;
        const values = new Float32Array(analyser.fftSize);
        setInterval(() => {
          analyser.getFloatTimeDomainData(values);
          if (values.some(v => Math.abs(v) > 0.0008)) sounding.push(performance.timeOrigin + performance.now());
        }, 5);
        // Keep the tap in the rendered graph with zero gain.
        const silent = this.context.createGain();
        silent.gain.value = 0;
        connect.call(analyser, silent);
        connect.call(silent, target);
        taps.set(this.context, analyser);
      }
      connect.call(this, analyser);
    }
    return connect.call(this, target, ...args);
  };
  const send = RTCDataChannel.prototype.send;
  const start = OscillatorNode.prototype.start;
  window.scheduledPads = 0;
  OscillatorNode.prototype.start = function(when) {
    if (this.type === "triangle" && when > this.context.currentTime + 0.5) scheduledPads++;
    return start.apply(this, arguments);
  };
  window.padArrivals = 0;
  const watch = channel => channel.addEventListener("message", e => {
    if (typeof e.data === "string" && JSON.parse(e.data).type === "pad") padArrivals++;
  });
  const create = rtc.prototype.createDataChannel;
  rtc.prototype.createDataChannel = function() {
    const channel = create.apply(this, arguments);
    watch(channel);
    return channel;
  };
  const remote = RTCPeerConnection;
  window.RTCPeerConnection = class extends remote {
    constructor(...args) {
      super(...args);
      this.addEventListener("datachannel", event => watch(event.channel));
    }
  };
  window.noteDelay = 0;
  window.packets = [];
  RTCDataChannel.prototype.send = function(data) {
    window.packets.push(data);
    if (JSON.parse(data).type === "pad" && window.noteDelay) {
      setTimeout(() => { if (this.readyState === "open") send.call(this, data); }, window.noteDelay);
    } else send.call(this, data);
  };
  document.addEventListener("pointerdown", e => {
    if (e.target.closest("[data-key]")) window.struck = performance.timeOrigin + performance.now();
  }, true);
})();
"""


async def code(page):
    try:
        await page.wait_for_function("document.querySelector('#outgoing').value.length > 0", timeout=25000)
    except PlaywrightTimeout as exc:
        raise AssertionError(await page.locator("#status").inner_text()) from exc
    return await page.locator("#outgoing").input_value()


async def wait_clock(page):
    await page.wait_for_function("document.querySelector('#timing').textContent.includes('Round trip')")


async def check_microphone(page):
    player = page.locator("#partner-audio")
    if await page.locator("#listen").is_visible():
        await page.click("#listen")
    await page.wait_for_function("""async () => [...(await pcs.at(-1).getStats()).values()]
        .some(s => s.type === 'inbound-rtp' && s.kind === 'audio' && s.totalAudioEnergy > 0)""")
    # Capture the media element that plays to the listener. Decode its audio and
    # compare the injected 330 Hz tone with a frequency absent from the source.
    levels = await player.evaluate("""async el => {
        if (el.paused || el.muted || !el.volume) throw Error('Remote player is silent');
        const recorder = new MediaRecorder(el.captureStream(), {mimeType:'audio/webm;codecs=opus'});
        const chunks = [];
        recorder.ondataavailable = e => chunks.push(e.data);
        const done = new Promise((resolve, reject) => {
          recorder.onstop = resolve;
          recorder.onerror = e => reject(e.error);
        });
        recorder.start();
        await new Promise(resolve => setTimeout(resolve, 1100));
        recorder.stop();
        await done;
        const decoder = new AudioContext();
        try {
          const buffer = await decoder.decodeAudioData(await new Blob(chunks).arrayBuffer());
          const pcm = buffer.getChannelData(0);
          const length = Math.min(Math.floor(buffer.sampleRate / 5), pcm.length >> 1);
          const start = pcm.length >> 1;
          return [330, 1000].map(hz => {
            let re = 0, im = 0;
            for (let i = 0; i < length; i++) {
              const phase = i * 2 * Math.PI * hz / buffer.sampleRate;
              re += pcm[start+i] * Math.cos(phase);
              im += pcm[start+i] * Math.sin(phase);
            }
            return 2 * Math.hypot(re, im) / length;
          });
        } finally { await decoder.close(); }
    }""")
    assert levels[0] > max(0.001, levels[1] * 8), levels
    print(f"Remote player PCM: 330 Hz {levels[0]:.4f}, 1 kHz {levels[1]:.5f}")


async def check_diagnostics(page, relayed):
    panel = page.get_by_text("Check connection quality", exact=True)
    await panel.press("Enter")
    expected = "relayed (TURN)" if relayed else "direct"
    await page.wait_for_function(
        "expected => document.querySelector('#link-route').textContent.includes(expected)", arg=expected,
    )
    assert "no measured audio" in await page.locator("#link-audio").inner_text()
    await panel.press("Enter")
    await page.wait_for_function("!document.querySelector('#link-diagnostics').open")


async def check_beat(host, guest):
    # Local-only session. Test the negotiated interval with actual data channels
    # and the decoded oscillator output. This is not a WAN or loudspeaker test.
    for page in [host, guest]:
        assert await page.input_value("#route") == "local"
    await host.select_option("#mode", "beat")
    await host.click("#host")
    await guest.fill("#incoming", await code(host))
    await guest.click("#accept")
    await host.fill("#incoming", await code(guest))
    await host.click("#accept")
    await asyncio.gather(wait_clock(host), wait_clock(guest))
    for page in [host, guest]:
        assert await page.input_value("#mode") == "beat"
        assert "pad delay 1 beat (400 ms" in await page.inner_text("#timing")
        assert await page.evaluate("""pcs.at(-1).getConfiguration().iceServers.length === 0 &&
                                      pcs.at(-1).getSenders().every(s => s.track === null)""")
    for sender, receiver in [(host, guest), (guest, host)]:
        await sender.evaluate("sounding.length = 0; window.noteDelay = 220")
        await receiver.evaluate("sounding.length = 0")
        await sender.locator('[data-key="4"]').click()
        await receiver.wait_for_function("sounding.length > 0", timeout=2500)
        hit, local = await sender.evaluate("[struck, sounding[0]]")
        remote = await receiver.evaluate("sounding[0]")
        assert 0 <= local - hit < 180, local - hit
        assert abs(remote - hit - 400) < 110, remote - hit
        print(f"Beat PCM with 220 ms injected delay: local {local-hit:.1f} ms, remote {remote-hit:.1f} ms")
        await receiver.wait_for_timeout(350)
    await host.evaluate("window.noteDelay = 550")
    await guest.evaluate("sounding.length = 0")
    await host.locator('[data-key="5"]').click()
    await guest.wait_for_function("document.querySelector('#timing').textContent.includes('skipped 1')", timeout=2500)
    await guest.wait_for_timeout(450)
    assert not await guest.evaluate("sounding.length")
    assert await guest.input_value("#mode") == "beat"
    await host.click("#leave")
    await guest.wait_for_function("document.querySelector('#leave').hidden")


async def check_flow(page, linked):
    await page.emulate_media(reduced_motion="reduce")
    await page.click("#flow-button")
    assert await page.is_hidden("#flow-canvas")
    assert "reduzieren" in await page.inner_text("#flow-hint")
    await page.emulate_media(reduced_motion="no-preference")
    await page.click("#flow-button")
    await page.wait_for_function("""!document.querySelector('#flow-canvas').hidden ||
                                   document.querySelector('#flow-button').getAttribute('aria-pressed') === 'false'""")
    text = await page.inner_text("#flow-hint")
    assert await page.is_visible("#flow-canvas"), text
    assert ("Gemeinsame Jam-Uhr" if linked else "Solo") in text, text
    sample = """() => document.querySelector('#flow-canvas').toDataURL()"""
    before = await page.evaluate(sample)
    assert len(before) > 4000
    await page.wait_for_function("old => (" + sample + ")() !== old", arg=before, timeout=8000)
    await page.click("#flow-button")
    assert await page.is_hidden("#flow-canvas")
    assert not await page.evaluate("document.documentElement.scrollWidth > innerWidth")
    print("Elbe flow rendered, motion preference and stop checked:", text, flush=True)


async def test(options, url, microphone):
    async with async_playwright() as pw:
        launch = dict(executable_path=options.chromium, args=[
            "--no-sandbox", "--use-fake-device-for-media-stream", f"--use-file-for-fake-audio-capture={microphone}", "--use-fake-ui-for-media-stream",
            "--allow-loopback-in-peer-connection", "--disable-background-timer-throttling", "--disable-renderer-backgrounding",
        ])
        browsers = [await pw.chromium.launch(**launch) for _ in range(2)]
        try:
            pages = []
            errors = []
            for browser in browsers:
                page = await browser.new_page(viewport={"width": 360, "height": 780})
                page.on("pageerror", lambda exc: errors.append(str(exc)))
                await page.add_init_script(PROBE)
                await page.goto(url)
                assert await page.is_hidden("#link-diagnostics")
                await page.get_by_text("Network settings", exact=True).click()
                await page.select_option("#route", "relay" if options.turn else "local")
                if options.turn:
                    await page.fill("#relay", options.turn)
                    await page.fill("#user", options.turn_user)
                    await page.fill("#pass", options.turn_password)
                assert await page.evaluate("document.documentElement.scrollWidth <= innerWidth && pcs.length === 0")
                assert await page.locator("#mic").is_disabled()
                pages.append(page)
            host, guest = pages
            if options.director:
                await check_flow(host, False)
                assert await host.evaluate("pcs.length === 0")
            await guest.fill("#incoming", "incomplete")
            await guest.click("#accept")
            assert "complete World Jam" in await guest.locator("#status").inner_text()
            await host.click("#host")
            await guest.fill("#incoming", await code(host))
            await guest.click("#accept")
            await host.fill("#incoming", await code(guest))
            await host.click("#accept")
            await asyncio.gather(wait_clock(host), wait_clock(guest))
            for page in pages:
                assert await page.evaluate("pcs[0].getSenders().every(s => s.track === null)")
            candidates = await host.evaluate("""async () => {
                const stats = await pcs[0].getStats();
                const transport = [...stats.values()].find(x => x.type === 'transport');
                const pair = stats.get(transport.selectedCandidatePairId);
                return [pair.localCandidateId, pair.remoteCandidateId].map(id => stats.get(id).candidateType);
            }""")
            if options.turn:
                assert candidates == ["relay", "relay"], candidates
            else:
                for page in pages:
                    assert await page.evaluate("pcs[0].getConfiguration().iceServers.length === 0")
            if options.director:
                await asyncio.gather(check_flow(host, True), check_flow(guest, True))
            await check_diagnostics(host, bool(options.turn))
            for page in pages:
                await page.click("#r-start")
                assert await page.is_hidden("#r-stop")
                await page.select_option("#r-mode", "jam")
                await page.evaluate("packets.length = 0")
                await page.click("#r-start")
                await page.wait_for_function("document.querySelector('#r-cue').textContent.includes('Phrase')")
                await page.click("#mic")
                assert await page.evaluate("pcs[0].getSenders().every(s => s.track === null)")
            await host.wait_for_timeout(1700)
            for page in pages:
                assert await page.evaluate("""packets.length > 0 && packets.every(p => {
                    const m = JSON.parse(p);
                    const keys = Object.keys(m).sort().join(',');
                    return (m.type==='ping' && keys==='id,type') ||
                           (m.type==='pong' && keys==='anchor,id,t1,t2,type');
                })""")
            samples = await asyncio.gather(*(page.evaluate("""() => {
                const v = document.querySelector('#r-orb').style.transform;
                return +v.slice(6,-1);
            }""") for page in pages))
            assert abs(samples[0]-samples[1]) < 0.12, samples
            print("Linked Resonance · wave scales", samples, "· only clock packets and no microphone")
            for page in pages:
                await page.click("#r-stop")
            # The sender sounds with no network wait. Added note transit delay should
            # not move a remote note that arrives inside the one-bar window.
            for sender, receiver in [(host, guest), (guest, host)]:
                await sender.evaluate("sounding.length = 0; window.noteDelay = 220")
                await receiver.evaluate("sounding.length = 0")
                await sender.locator('[data-key="3"]').click()
                await receiver.wait_for_function("sounding.length > 0", timeout=5000)
                hit, local = await sender.evaluate("[struck, sounding[0]]")
                remote = await receiver.evaluate("sounding[0]")
                assert 0 <= local - hit < 180, local - hit
                assert abs((remote - hit) - 1600) < 140, remote - hit
                print(f"PCM at browser output: local {local-hit:.1f} ms; remote {remote-hit:.1f} ms")
                await receiver.wait_for_timeout(350)
            await host.evaluate("window.noteDelay = 1950")
            await guest.evaluate("sounding.length = 0")
            await host.locator('[data-key="0"]').focus()
            await host.keyboard.press("Space")
            await guest.wait_for_function("document.querySelector('#timing').textContent.includes('skipped 1')")
            assert not await guest.evaluate("sounding.length")
            # One scheduled strike and one still in transit must both stay quiet
            # across a receiver pause. Require actual delivery and a fresh control.
            await guest.evaluate("padArrivals = scheduledPads = sounding.length = 0")
            await host.evaluate("window.noteDelay = 0")
            await host.locator('[data-key="3"]').click()
            await guest.wait_for_function("scheduledPads === 1 && padArrivals === 1", timeout=2500)
            await host.evaluate("window.noteDelay = 850")
            await host.locator('[data-key="2"]').click()
            await guest.evaluate("window.dispatchEvent(new Event('echoelInactive'))")
            await guest.wait_for_timeout(160)
            await guest.evaluate("window.dispatchEvent(new Event('echoelActive'))")
            assert await guest.evaluate("padArrivals === 1")
            await guest.wait_for_function("padArrivals === 2", timeout=3000)
            await guest.wait_for_timeout(1900)
            assert await guest.evaluate("scheduledPads === 1 && sounding.length === 0")
            await host.evaluate("window.noteDelay = 0")
            await host.locator('[data-key="5"]').click()
            await guest.wait_for_function("padArrivals === 3 && scheduledPads === 2 && sounding.length > 0", timeout=5000)
            print("Receiver pause: scheduled and delayed strikes muted, new strike rendered", flush=True)
            await guest.wait_for_timeout(350)
            await host.click("#click")
            assert await host.locator("#click").get_attribute("aria-pressed") == "true"
            await host.click("#click")
            await host.click("#mic")
            await host.wait_for_function("document.querySelector('#mic').getAttribute('aria-pressed') === 'true'")
            await host.select_option("#r-mode", "jam")
            await host.click("#r-start")
            assert await host.is_hidden("#r-stop")
            await check_microphone(guest)
            # Verify real browser parameters, independently of the visible target.
            await host.wait_for_function("""() => {
                const sender = pcs[0].getSenders().find(s => s.track);
                const bound = sender?.getParameters().encodings?.[0]?.maxBitrate;
                return [48000,80000,128000,192000,256000].includes(bound) &&
                    document.querySelector('#quality').textContent.includes(bound/1000 + " kb/s");
            }""", timeout=10000)
            print("Live Opus sender limit confirmed by Chromium",flush=True)
            await guest.get_by_text("Check connection quality", exact=True).press("Enter")
            await guest.wait_for_function("document.querySelector('#link-audio').textContent.includes('RTP jitter')")
            await guest.get_by_text("Check connection quality", exact=True).press("Enter")
            await host.evaluate("window.testMic = pcs[0].getSenders().find(s => s.track).track")
            await host.click("#mic")
            assert await host.evaluate("testMic.readyState === 'ended'")
            await guest.click("#mic")
            await guest.wait_for_function("document.querySelector('#mic').getAttribute('aria-pressed') === 'true'")
            await check_microphone(host)
            await guest.evaluate("window.testMic = pcs[0].getSenders().find(s => s.track).track")
            await host.click("#leave")
            await guest.wait_for_function("document.querySelector('#leave').hidden && testMic.readyState === 'ended'")
            assert await guest.is_hidden("#link-diagnostics")
            assert await host.is_hidden("#link-diagnostics")
            if not options.turn:
                await check_beat(host, guest)
            # Rejoin with a fresh code in live mode. 220 ms of simulated transit
            # should be audible here, with none of the intentional extra bar.
            if options.turn:
                for page in pages:
                    await page.fill("#pass", options.turn_password)
            await host.select_option("#mode", "live")
            await host.click("#host")
            await guest.fill("#incoming", await code(host))
            await guest.click("#accept")
            await host.fill("#incoming", await code(guest))
            await host.click("#accept")
            await asyncio.gather(wait_clock(host), wait_clock(guest))
            await host.evaluate("window.noteDelay = 220")
            await guest.evaluate("sounding.length = 0")
            await host.locator('[data-key="4"]').click()
            await guest.wait_for_function("sounding.length > 0")
            live_delay = await guest.evaluate("sounding[0]") - await host.evaluate("struck")
            assert 180 < live_delay < 550, live_delay
            print(f"Live pad with 220 ms injected delay: {live_delay:.1f} ms")
            await paired(host, guest, microphone.parent)
            await host.click("#mic")
            await host.wait_for_function("document.querySelector('#mic').getAttribute('aria-pressed') === 'true'")
            await host.evaluate("""() => {
                window.testMic = pcs.at(-1).getSenders().find(s => s.track).track;
                window.dispatchEvent(new Event('echoelShield'));
                window.dispatchEvent(new Event('echoelActive'));
            }""")
            assert await host.evaluate("testMic.readyState === 'ended' && pcs.at(-1).connectionState === 'closed'")
            assert await host.locator('#mic').get_attribute('aria-pressed') == 'false'
            assert not errors, errors
            print("ICE path:", json.dumps(candidates), "· bidirectional pads, late drop, live microphone and teardown passed")
        finally:
            await asyncio.gather(*(b.close() for b in browsers))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chromium")
    parser.add_argument("--director", type=Path)
    parser.add_argument("--turn", help="optional test TURN URI")
    parser.add_argument("--turn-user", default="jam-test")
    parser.add_argument("--turn-password", default="jam-test")
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        portable = Path(tmp) / "WorldJam.html"
        command = [sys.executable, Path(__file__).resolve().parents[1] / "WorldJam/standalone.py", portable]
        if options.director:
            command.extend(["--director", options.director])
        subprocess.run(command, check=True)
        microphone = Path(tmp) / "microphone.wav"
        with wave.open(str(microphone), "wb") as wav:
            wav.setparams((1, 2, 48000, 0, "NONE", "not compressed"))
            wav.writeframes(b"".join(struct.pack("<h", round(8192 * math.sin(2 * math.pi * 330 * i / 48000)))
                                     for i in range(48000)))
        asyncio.run(test(options, portable.as_uri(), microphone))
