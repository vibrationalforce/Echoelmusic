"""Test the website as installed content without a real store account, payment or upload."""
from argparse import ArgumentParser
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import ssl
import subprocess
from tempfile import TemporaryDirectory
from pathlib import Path
from threading import Thread
import math
import struct
import wave
from playwright.sync_api import sync_playwright, expect

DOCS = Path(__file__).resolve().parents[2] / 'docs'

class LocalSite(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

def brand_font_faces(page):
    return page.evaluate("""async () => {
        const font = 'Atkinson Hyperlegible';
        return Promise.all(['400', '700'].map(async weight => {
            try {
                const faces = await document.fonts.load(weight + ' 16px "' + font + '"');
                return faces.some(face => face.family.replace(/["']/g, '') === font
                    && face.weight === weight && face.status === 'loaded');
            } catch {
                return false;
            }
        }));
    }""")


def expect_echoel_brand(page, control):
    actual = page.evaluate("""async (selector) => {
        await document.fonts.ready;
        const body = getComputedStyle(document.body);
        const control = document.querySelector(selector);
        return {
            style: Boolean(document.querySelector('link[href="../shared.css"]').sheet),
            background: body.backgroundColor,
            foreground: body.color,
            font: body.fontFamily,
            width: control.getBoundingClientRect().width,
            height: control.getBoundingClientRect().height,
            overflow: document.documentElement.scrollWidth > innerWidth
        };
    }""", control)
    assert actual['style'] and not actual['overflow'], actual
    assert actual['background'] == 'rgb(0, 0, 0)', actual
    assert actual['foreground'] == 'rgb(224, 224, 224)', actual
    assert 'Atkinson Hyperlegible' in actual['font'], actual
    assert brand_font_faces(page) == [True, True]
    assert min(actual['width'], actual['height']) >= 44, actual


def exercise_wav_loop(page, host, temp):
    source = temp / "input.wav"
    rate = 16000
    frames = b"".join(struct.pack("<hh", int(14000 * math.sin(2 * math.pi * 220 * i / rate)),
                                 int(8500 * math.sin(2 * math.pi * 330 * i / rate)))
                      for i in range(rate))
    with wave.open(str(source), "wb") as file:
        file.setparams((2, 2, rate, 0, "NONE", "not compressed"))
        file.writeframes(frames)
    page.get_by_role('link', name='Open a WAV and play a loop').click()
    expect(page.get_by_role('heading', name='WAV Loop')).to_be_visible()
    expect_echoel_brand(page, '#audio')
    page.locator('#audio').set_input_files({
        'name': 'bad.wav', 'mimeType': 'audio/wav', 'buffer': b'not a wave'})
    expect(page.locator('#status')).to_contain_text('Invalid WAV size')
    expect(page.locator('#play')).to_be_disabled()
    page.locator('#audio').set_input_files(source)
    expect(page.locator('#file-info')).to_contain_text('16000 Hz · stereo')
    page.locator('#start').fill('0.25')
    page.locator('#end').fill('0.75')
    page.evaluate("""() => {
        const original = AudioBufferSourceNode.prototype.start;
        const stop = AudioBufferSourceNode.prototype.stop;
        AudioBufferSourceNode.prototype.stop = function (...args) {
            stop.apply(this, args);
            if (this === window.observedNode) window.observedStopAt = args[0] ?? null;
        };
        AudioBufferSourceNode.prototype.start = function (...args) {
            original.apply(this, args);
            window.observedLoop = [this.loop, this.loopEnd, this.buffer.length,
                this.buffer.sampleRate, this.buffer.numberOfChannels,
                this.buffer.getChannelData(1).some(sample => sample !== 0)];
            // Int16 values scale exactly in Float32, so both full channels can
            // be compared without tolerances or analyser timing.
            window.observedNode = this;
            window.observedStartAt = args[0];
            window.observedStopAt = null;
            window.observedRate = this.playbackRate.value;
            window.observedSourceBuffer = this.buffer;
            window.observedPCM = Array.from({length: this.buffer.numberOfChannels}, (_, c) =>
                Array.from(this.buffer.getChannelData(c), sample => sample * 32768));
        };
    }""")
    page.get_by_role('button', name='Play loop').click()
    expect(page.locator('#status')).to_have_text('Playing loop.')
    assert page.evaluate('window.observedLoop') == [True, 0.5, 8000, rate, 2, True]
    page.locator('#end').fill('0.8')
    expect(page.locator('#status')).to_contain_text('Stopped')
    expect(page.get_by_role('button', name='Play loop')).to_be_enabled()
    page.get_by_text('Audition eight slices', exact=True).click()
    pad = page.get_by_role('button', name='Play slice 8 of 8')
    assert pad.bounding_box()['height'] >= 44
    pad.press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    assert page.evaluate('window.observedLoop') == [False, 0, 1100, rate, 2, True]
    expect(page.locator('#start')).to_have_value('0.25')
    expect(page.locator('#end')).to_have_value('0.8')
    def expect_pad_pcm(start, end, reverse=False):
        stereo = list(struct.iter_unpack("<hh", frames[start * 4:end * 4]))
        if reverse:
            stereo.reverse()
        expected = [list(samples) for samples in zip(*stereo)]
        actual = page.evaluate('window.observedPCM')
        for channel in range(2):
            assert actual[channel] == expected[channel], (
                f"slice [{start}, {end}) channel {channel}: incorrect PCM")

    expect_pad_pcm(11700, 12800)

    def save_prepared_wav(filename):
        with page.expect_download() as save:
            page.get_by_role('link', name='Save WAV').click()
        path = temp / filename
        save.value.save_as(path)
        return path

    page.get_by_role('button', name='Prepare WAV').click()
    before = save_prepared_wav('before-cut.wav')
    with wave.open(str(before), "rb") as file:
        assert (file.getnchannels(), file.getsampwidth(), file.getframerate(), file.getnframes()) == (2, 2, rate, 8800)
        assert file.readframes(8800) == frames[4000 * 4:12800 * 4]

    page.get_by_label('Boundary after slice').select_option('7')
    boundary_time = page.get_by_label('Boundary time (seconds)')
    boundary_time.fill('0.81')
    page.get_by_role('button', name='Apply boundary').click()
    expect(page.locator('#status')).to_contain_text('strictly between')
    boundary_time.fill('0.7')
    page.get_by_role('button', name='Apply boundary').click()
    expect(page.locator('#status')).to_have_text('Boundary after slice 7 moved.')
    pad.press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    assert page.evaluate('window.observedLoop') == [False, 0, 1600, rate, 2, True]
    expect_pad_pcm(11200, 12800)
    page.get_by_role('button', name='Play slice 7 of 8').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 7 finished.')
    expect_pad_pcm(10600, 11200)
    expect(page.locator('#start')).to_have_value('0.25')
    expect(page.locator('#end')).to_have_value('0.8')
    assert save_prepared_wav('after-cut.wav').read_bytes() == before.read_bytes()
    page.get_by_role('button', name='Reset to equal slices').click()
    pad.press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    assert page.evaluate('window.observedLoop') == [False, 0, 1100, rate, 2, True]
    expect_pad_pcm(11700, 12800)

    direction = page.get_by_label('Slice to edit')
    direction.select_option('8')
    toggle = page.get_by_role('button', name='Reverse slice 8')
    assert min(toggle.bounding_box()['width'], toggle.bounding_box()['height']) >= 44
    toggle.press('Space')
    expect(toggle).to_have_attribute('aria-pressed', 'true')
    page.get_by_role('button', name='Play slice 8 of 8, reversed').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    expect_pad_pcm(11700, 12800, reverse=True)
    page.get_by_role('button', name='Play slice 7 of 8').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 7 finished.')
    expect_pad_pcm(10600, 11700)
    assert save_prepared_wav('after-reverse.wav').read_bytes() == before.read_bytes()
    pitch = page.get_by_label('Slice pitch (tape speed)')
    assert min(pitch.bounding_box()['width'], pitch.bounding_box()['height']) >= 44
    pitch.select_option('12')
    expect(pitch).to_have_value('12')
    page.get_by_role('button', name='Play slice 8 of 8, reversed, pitch +12 semitones').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    expect_pad_pcm(11700, 12800, reverse=True)
    assert page.evaluate('window.observedRate') == 2
    # Feed the exact scheduled native node settings into an independent offline
    # render and measure the two audible frequencies and the octave's duration.
    heard = page.evaluate("""async () => {
        const input = window.observedSourceBuffer;
        const output = new OfflineAudioContext(2, 1024, input.sampleRate);
        const pad = output.createBufferSource();
        pad.buffer = input;
        pad.playbackRate.value = window.observedRate;
        pad.connect(output.destination);
        pad.start();
        const rendered = await output.startRendering();
        return [0, 1].map(c => {
            const pcm = rendered.getChannelData(c);
            const crossings = [];
            for (let i = 9; i < 510; i++) if (pcm[i - 1] <= 0 && pcm[i] > 0) crossings.push(i);
            return {
                hz: rendered.sampleRate * (crossings.length - 1) / (crossings.at(-1) - crossings[0]),
                audible: pcm.slice(0, 535).some(x => Math.abs(x) > 0.1),
                tail: Math.max(...pcm.slice(580).map(Math.abs))
            };
        });
    }""")
    for result, hz in zip(heard, [440, 660]):
        assert result['audible'] and abs(result['hz'] - hz) < 3 and result['tail'] < 1e-6, result
    repeat = page.get_by_label('Slice repeats')
    assert min(repeat.bounding_box()['width'], repeat.bounding_box()['height']) >= 44
    repeat.select_option('4')
    page.get_by_role('button', name='Play slice 8 of 8, reversed, pitch +12 semitones, 4 times').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    expect_pad_pcm(11700, 12800, reverse=True)
    assert page.evaluate('window.observedLoop')[0]
    assert math.isclose(page.evaluate('window.observedStopAt - window.observedStartAt'), 0.1375, abs_tol=1e-8)
    heard_repeat = page.evaluate("""async () => {
        const input = window.observedSourceBuffer;
        const repeatDuration = window.observedStopAt - window.observedStartAt;
        const out = new OfflineAudioContext(2, 2400, input.sampleRate);
        const pad = out.createBufferSource();
        pad.buffer = input;
        pad.playbackRate.value = window.observedRate;
        pad.loop = window.observedLoop[0];
        pad.loopEnd = window.observedLoop[1];
        pad.connect(out.destination);
        pad.start(0);
        pad.stop(repeatDuration);
        const result = await out.startRendering();
        return [0, 1].map(c => {
            const pcm = result.getChannelData(c);
            const first = pcm.slice(12, 538);
            const errors = [1, 2, 3].map(n =>
                Math.max(...first.map((x, i) => Math.abs(x - pcm[550 * n + 12 + i]))));
            return [Math.max(...first.map(Math.abs)), ...errors, Math.max(...pcm.slice(2215).map(Math.abs))];
        });
    }""")
    for result in heard_repeat:
        assert result[0] > 0.25 and max(result[1:]) < 0.00005, result
    assert save_prepared_wav('after-repeat.wav').read_bytes() == before.read_bytes()
    direction.select_option('7')
    expect(pitch).to_have_value('0')
    expect(repeat).to_have_value('1')
    page.get_by_role('button', name='Play slice 7 of 8').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 7 finished.')
    assert page.evaluate('window.observedRate') == 1
    expect_pad_pcm(10600, 11700)
    assert save_prepared_wav('after-pitch.wav').read_bytes() == before.read_bytes()
    direction.select_option('8')
    expect(pitch).to_have_value('12')
    expect(repeat).to_have_value('4')
    repeat.select_option('1')
    page.get_by_role('button', name='Play loop').press('Enter')
    expect(page.locator('#status')).to_have_text('Playing loop.')
    expect_pad_pcm(4000, 12800)
    assert page.evaluate('window.observedRate') == 1
    page.get_by_role('button', name='Stop', exact=True).press('Enter')
    toggle.press('Space')
    expect(toggle).to_have_attribute('aria-pressed', 'false')
    pitch.select_option('0')
    pad.press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    expect_pad_pcm(11700, 12800)
    pitch.select_option('-12')
    page.get_by_role('button', name='Play slice 8 of 8, pitch -12 semitones').press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    assert page.evaluate('window.observedRate') == 0.5
    toggle.press('Space')
    repeat.select_option('2')
    page.locator('#end').fill('0.1')
    page.get_by_role('button', name='Prepare WAV').click()
    expect(page.locator('#status')).to_contain_text('end after start')
    expect(page.locator('#download')).to_be_hidden()
    page.locator('#end').fill('0.75')
    expect(toggle).to_have_attribute('aria-pressed', 'false')
    expect(pitch).to_have_value('0')
    expect(repeat).to_have_value('1')
    page.get_by_role('button', name='Prepare WAV').click()
    with page.expect_download() as save:
        page.get_by_role('link', name='Save WAV').click()
    exported = temp / "export.wav"
    save.value.save_as(exported)
    with wave.open(str(exported), "rb") as file:
        assert (file.getnchannels(), file.getsampwidth(), file.getframerate(), file.getnframes()) == (2, 2, rate, 8000)
        assert file.readframes(8000) == frames[4000 * 4:12000 * 4]
    # The origin was stopped before the first visit to WAV Loop. A second offline
    # navigation and native file selection must play the exact export, not the original.
    page.reload()
    page.locator('#audio').set_input_files(exported)
    expect(page.locator('#file-info')).to_contain_text('0.500 s')
    page.get_by_role('button', name='Play loop').click()
    expect(page.locator('#status')).to_have_text('Playing loop.')
    page.get_by_role('button', name='Stop', exact=True).click()
    expect(page.locator('#status')).to_have_text('Playback stopped.')
    exercise_capture_isolation(page, temp, source, rate)
    exercise_mono_take_stop(page, temp, source)
    exercise_file_read_order(page, temp, source, rate)
    exercise_delayed_transport_stop(page, exported)


def exercise_capture_isolation(page, temp, source, rate):
    page.locator('#audio').set_input_files(source)
    expect(page.locator('#file-info')).to_contain_text('1.000 s')
    page.get_by_text('Audition eight slices', exact=True).click()
    page.get_by_text('Capture a pad take', exact=True).click()
    arm = page.get_by_role('button', name='Arm take')
    finish = page.get_by_role('button', name='Finish take')
    record = page.get_by_role('button', name='Record slice 8 of 8')
    ordinary = page.get_by_role('button', name='Play slice 7 of 8')
    hits = page.get_by_role('list', name='Captured pad hits').get_by_role('listitem')
    expect(record).to_be_disabled()
    arm.press('Enter')
    expect(page.get_by_role('button', name='Record slice 1 of 8')).to_be_focused()
    assert min(record.bounding_box()['width'], record.bounding_box()['height']) >= 44
    page.get_by_role('button', name='Play loop').press('Enter')
    expect(page.locator('#status')).to_have_text('Playing loop.')
    page.get_by_role('button', name='Stop', exact=True).press('Enter')
    ordinary.press('Enter')
    expect(page.locator('#status')).to_have_text('Slice 7 finished.')
    expect(hits).to_have_count(0)
    page.evaluate("""() => {
        const original = AudioBufferSourceNode.prototype.start;
        window.captureStarts = [];
        AudioBufferSourceNode.prototype.start = function (...args) {
            original.apply(this, args);
            window.captureStarts.push(args[0]);
        };
    }""")
    record.press('Enter')
    expect(hits).to_have_count(1)
    expect(hits.nth(0)).to_have_text('Slice 8 at frame 0 · source frames [14000, 16000) · forward · 0 semitones · 1 play')
    expect(page.locator('#status')).to_have_text('Slice 8 finished.')
    page.get_by_label('Slice to edit').select_option('8')
    page.get_by_role('button', name='Reverse slice 8').press('Space')
    page.get_by_label('Slice pitch (tape speed)').select_option('12')
    page.get_by_label('Slice repeats').select_option('2')
    record.press('Enter')
    expect(hits).to_have_count(2)
    times = page.evaluate('window.captureStarts')
    assert len(times) == 2 and times[1] > times[0]
    offset = math.floor((times[1] - times[0]) * rate + 0.5)
    expect(hits.nth(1)).to_have_text(f'Slice 8 at frame {offset} · source frames [14000, 16000) · reverse · +12 semitones · 2 plays')
    finish.press('Enter')
    expect(record).to_be_disabled()
    expect(page.locator('#take-status')).to_have_text('Take ready. 2 hits.')
    # Observe the actual native graph submitted by Play captured take, replay
    # those parameters in an offline context, and compare with independent PCM.
    page.evaluate("""() => {
        window.takeNodes = [];
        const original = AudioBufferSourceNode.prototype.start;
        const stop = AudioBufferSourceNode.prototype.stop;
        AudioBufferSourceNode.prototype.stop = function (...args) {
            stop.apply(this, args);
            const entry = window.takeNodes.find(item => item.node === this);
            if (entry) entry.until = args[0] ?? null;
        };
        AudioBufferSourceNode.prototype.start = function (...args) {
            original.apply(this, args);
            window.takeNodes.push({node: this, at: args[0], offset: args[1]});
        };
    }""")
    replay = page.get_by_role('button', name='Play captured take')
    replay.press('Enter')
    expect(page.locator('#status')).to_have_text('Playing captured take.')
    graph = page.evaluate("""() => {
        const first = window.takeNodes[0].at;
        return window.takeNodes.map(({node, at, until, offset}) =>
            [at - first, until - at, offset, node.playbackRate.value, node.loop,
             node.loopStart, node.loopEnd, node.buffer.numberOfChannels]);
    }""")
    assert len(graph) == 2 and graph[0][3:] == [1, False, 0, 0, 2]
    assert graph[1][3:] == [2, True, 0, 0.125, 2]
    assert math.isclose(graph[1][0], offset / rate, abs_tol=1e-8)
    assert math.isclose(graph[0][1], min(0.125, offset / rate), abs_tol=1e-8)
    assert math.isclose(graph[1][1], 0.125, abs_tol=1e-8)
    replayed = page.evaluate("""async ({offset, rate}) => {
        const out = new OfflineAudioContext(2, offset + 2048, rate);
        const entries = window.takeNodes.slice(), first = entries[0].at;
        for (const item of entries) {
            const pad = out.createBufferSource();
            pad.buffer = item.node.buffer; pad.playbackRate.value = item.node.playbackRate.value;
            pad.loop = item.node.loop; pad.loopStart = item.node.loopStart; pad.loopEnd = item.node.loopEnd;
            pad.connect(out.destination);
            pad.start(item.at - first, item.offset); pad.stop(item.until - first);
        }
        const rendered = await out.startRendering();
        return [0, 1].map(c => {
            const pcm = rendered.getChannelData(c);
            return [Array.from(pcm.slice(16, 48), x => x * 32768),
                    Array.from(pcm.slice(offset + 16, offset + 48), x => x * 32768),
                    Array.from(pcm.slice(offset + 1016, offset + 1048), x => x * 32768),
                    Math.max(...pcm.slice(offset + 2016).map(Math.abs))];
        });
    }""", {'offset': offset, 'rate': rate})
    with wave.open(str(source), "rb") as file:
        stereo = list(struct.iter_unpack("<hh", file.readframes(rate)))
    for c, (forward, backwards, again, tail) in enumerate(replayed):
        assert max(abs(value - stereo[14016 + i][c]) for i, value in enumerate(forward)) <= 2
        expected = [stereo[15999 - 2 * (16 + i)][c] for i in range(32)]
        # Native resampling at an octave may filter the PCM; verify both
        # channels separately against the independent source with tolerance.
        assert max(abs(a - b) for a, b in zip(backwards, expected)) < 100
        assert max(abs(a - b) for a, b in zip(backwards, again)) < 4
        assert tail < 1e-6
    expect(page.locator('#status')).to_have_text('Captured take finished.')
    expect(hits).to_have_count(2)
    replay.press('Enter')
    page.get_by_role('button', name='Stop', exact=True).press('Enter')
    expect(page.locator('#status')).to_have_text('Playback stopped.')
    expect(replay).to_be_enabled()
    expect(hits).to_have_count(2)
    # The replay probes above also see offline starts. Reset the live witness
    # before the later delayed-Record cancellation check.
    page.evaluate('window.captureStarts.length = 0')
    page.get_by_role('button', name='Remove last hit').press('Enter')
    expect(hits).to_have_count(1)
    expect(hits.nth(0)).to_contain_text('forward · 0 semitones · 1 play')
    page.locator('#end').fill('0.9')
    expect(hits).to_have_count(1)
    expect(hits.nth(0)).to_contain_text('[14000, 16000)')
    page.locator('#audio').set_input_files(source)
    expect(page.locator('#take-status')).to_have_text('No take. 0 hits.')
    expect(hits).to_have_count(0)
    expect(arm).to_be_enabled()
    arm.press('Enter')
    page.evaluate("""() => {
        const prototype = (window.AudioContext || window.webkitAudioContext).prototype;
        const resume = prototype.resume;
        prototype.resume = function (...args) {
            const resumed = resume.apply(this, args);
            prototype.resume = resume;
            return new Promise((resolve, reject) => {
                window.releaseCaptureResume = async () => {
                    try { resolve(await resumed); } catch (error) { reject(error); }
                    await new Promise(done => setTimeout(done, 0));
                };
            });
        };
    }""")
    record.press('Enter')
    page.wait_for_function("() => typeof window.releaseCaptureResume === 'function'")
    finish.press('Enter')
    # Re-arming before the old resume resolves must not capture the old trigger.
    arm.press('Enter')
    page.evaluate('() => window.releaseCaptureResume()')
    assert page.evaluate('window.captureStarts.length') == 0, 'Cancelled Record pad started audio'
    expect(hits).to_have_count(0)
    finish.press('Enter')
    # Two rapid triggers with a long repeating first hit. The replay graph
    # must truncate the first at the second, rather than layering their gain.
    arm.press('Enter')
    page.get_by_label('Slice to edit').select_option('8')
    page.get_by_label('Slice pitch (tape speed)').select_option('-12')
    page.get_by_label('Slice repeats').select_option('4')
    record.press('Enter')
    expect(hits).to_have_count(1)
    page.wait_for_function("""() => {
        const {node, at} = window.takeNodes.at(-1);
        return node.context.currentTime - at >= 0.06;
    }""")
    record.press('Enter')
    expect(hits).to_have_count(2)
    finish.press('Enter')
    page.evaluate('window.takeNodes.length = 0')
    replay.press('Enter')
    expect(page.locator('#status')).to_have_text('Playing captured take.')
    overlap = page.evaluate('window.takeNodes.map(({at, until}) => [at, until])')
    assert len(overlap) == 2 and 0 < overlap[1][0] - overlap[0][0] < 0.9
    assert math.isclose(overlap[0][1], overlap[1][0], abs_tol=1e-8), 'The previous repeating hit overlaps the next trigger'
    page.get_by_role('button', name='Stop', exact=True).press('Enter')
    # Both active and scheduled sources receive a real Stop and no new capture.
    assert page.evaluate('window.takeNodes.every(item => item.until === null)')
    expect(hits).to_have_count(2)

    exercise_take_file(page, temp, source, rate, hits)


def exercise_take_file(page, temp, source, rate, hits):
    page.get_by_role('button', name='Prepare take file').press('Enter')
    expect(page.locator('#status')).to_contain_text('Take file ready')
    with page.expect_download() as save:
        page.get_by_role('link', name='Save take file').click()
    exported = temp / "echoel-pad-take.json"
    save.value.save_as(exported)
    raw = json.loads(exported.read_text())
    dry = source.read_bytes()
    assert raw['format'] == 'echoel-pad-take' and raw['version'] == 1
    assert raw['source'] == {'sha256': hashlib.sha256(dry).hexdigest(),
                             'rate': rate, 'channels': 2, 'frames': rate}
    assert len(raw['events']) == 2 and raw['events'][0]['offset'] == 0
    assert raw['events'][1]['offset'] > 0
    assert all(e['count'] == 4 and e['semitones'] == -12 for e in raw['events'])
    assert 'audio' not in raw and exported.stat().st_size < 1800

    # An invalid replacement must preserve both prepared downloads and the live take.
    page.get_by_role('button', name='Prepare WAV').press('Enter')
    wav_link = page.get_by_role('link', name='Save WAV')
    take_link = page.get_by_role('link', name='Save take file')
    before_links = [link.get_attribute('href') for link in (wav_link, take_link)]
    before_info = page.locator('#file-info').inner_text()
    before_hits = hits.all_text_contents()
    page.locator('#audio').set_input_files({
        'name': 'bad-replacement.wav', 'mimeType': 'audio/wav', 'buffer': b'not a wave'})
    expect(page.locator('#status')).to_contain_text('Invalid WAV size')
    expect(hits).to_have_count(2)
    assert hits.all_text_contents() == before_hits
    assert page.locator('#file-info').inner_text() == before_info
    assert [link.get_attribute('href') for link in (wav_link, take_link)] == before_links
    expect(page.get_by_role('button', name='Play captured take')).to_be_enabled()
    for link, contents, name in ((wav_link, dry, 'kept.wav'), (take_link, exported.read_bytes(), 'kept.json')):
        with page.expect_download() as save:
            link.click()
        kept = temp / name
        save.value.save_as(kept)
        assert kept.read_bytes() == contents

    page.reload()
    page.get_by_text('Capture a pad take', exact=True).click()
    load_take = page.get_by_label('Open take file')
    wrong = temp / 'same-metadata.wav'
    changed = bytearray(dry)
    changed[-1] ^= 1
    wrong.write_bytes(changed)
    page.locator('#audio').set_input_files(wrong)
    expect(load_take).to_be_enabled()
    load_take.set_input_files(exported)
    expect(page.locator('#status')).to_have_text('This take belongs to a different WAV.')
    expect(hits).to_have_count(0)
    page.locator('#audio').set_input_files(source)
    expect(load_take).to_be_enabled()
    page.evaluate("""() => {
        const original = File.prototype.text;
        File.prototype.text = function () {
            const read = original.call(this);
            File.prototype.text = original;
            return new Promise(resolve => {
                window.releaseOldTake = async () => {
                    resolve(await read);
                    await new Promise(done => setTimeout(done, 0));
                };
            });
        };
    }""")
    load_take.set_input_files(exported)
    page.wait_for_function("() => typeof window.releaseOldTake === 'function'")
    page.locator('#audio').set_input_files(wrong)
    expect(load_take).to_be_enabled()
    page.evaluate('() => window.releaseOldTake()')
    expect(hits).to_have_count(0)
    expect(page.locator('#status')).to_contain_text('WAV ready')
    page.locator('#audio').set_input_files(source)
    expect(load_take).to_be_enabled()
    malformed = json.loads(exported.read_text())
    malformed['events'][1]['end'] = rate + 1
    load_take.set_input_files({'name': 'bad.json', 'mimeType': 'application/json',
                               'buffer': json.dumps(malformed).encode()})
    expect(page.locator('#status')).to_have_text('Invalid take hit.')
    expect(hits).to_have_count(0)
    load_take.set_input_files(exported)
    expect(page.locator('#status')).to_have_text('Take opened. The WAV and loop are unchanged.')
    expect(hits).to_have_count(2)
    expect(hits.nth(1)).to_contain_text(f'frame {raw["events"][1]["offset"]}')
    page.get_by_role('button', name='Play captured take').press('Enter')
    expect(page.locator('#status')).to_have_text('Playing captured take.')
    page.get_by_role('button', name='Stop', exact=True).press('Enter')
    page.get_by_role('button', name='Prepare WAV').press('Enter')
    with page.expect_download() as saved_wav:
        page.get_by_role('link', name='Save WAV').click()
    restored = temp / "unmodified-source.wav"
    saved_wav.value.save_as(restored)
    with wave.open(str(source), "rb") as before, wave.open(str(restored), "rb") as after:
        assert before.getparams() == after.getparams() and before.readframes(rate) == after.readframes(rate)


def exercise_mono_take_stop(page, temp, stereo_source):
    rate = 16000
    pcm = [(i * 13 + 7) % 31000 - 15500 for i in range(512)]
    mono = temp / "mono.wav"
    with wave.open(str(mono), "wb") as file:
        file.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        file.writeframes(struct.pack("<512h", *pcm))
    data = {"format": "echoel-pad-take", "version": 1,
            "source": {"sha256": hashlib.sha256(mono.read_bytes()).hexdigest(),
                       "channels": 1, "rate": rate, "frames": len(pcm)},
            "events": [
                {"slice": 0, "offset": 0, "start": 10, "end": 42, "reverse": False, "semitones": 0, "count": 1},
                {"slice": 2, "offset": 48000, "start": 50, "end": 114, "reverse": True, "semitones": 0, "count": 2}
            ]}
    page.reload()
    page.get_by_text('Capture a pad take', exact=True).click()
    page.locator('#audio').set_input_files(mono)
    expect(page.locator('#file-info')).to_contain_text('16000 Hz · mono')
    page.get_by_label('Open take file').set_input_files(
        {'name': 'mono-take.json', 'mimeType': 'application/json', 'buffer': json.dumps(data).encode()})
    expect(page.locator('#take-status')).to_have_text('Take ready. 2 hits.')
    replay = page.get_by_role('button', name='Play captured take')
    stop = page.get_by_role('button', name='Stop captured take')
    assert min(stop.bounding_box()['width'], stop.bounding_box()['height']) >= 44
    expect(stop).to_be_disabled()
    page.evaluate("""() => {
        const prototype = (window.AudioContext || window.webkitAudioContext).prototype;
        const resume = prototype.resume;
        prototype.resume = function (...args) {
            const resumed = resume.apply(this, args);
            prototype.resume = resume;
            return new Promise((resolve, reject) => {
                window.releasePreviewResume = async () => {
                    try { resolve(await resumed); } catch (error) { reject(error); }
                    await new Promise(done => setTimeout(done, 0));
                };
            });
        };
        window.monoNodes = [];
        const start = AudioBufferSourceNode.prototype.start;
        const stop = AudioBufferSourceNode.prototype.stop;
        AudioBufferSourceNode.prototype.start = function (...args) {
            start.apply(this, args);
            window.monoNodes.push({node: this, at: args[0], offset: args[1], stops: []});
        };
        AudioBufferSourceNode.prototype.stop = function (...args) {
            stop.apply(this, args);
            window.monoNodes.find(row => row.node === this)?.stops.push(args[0] ?? null);
        };
    }""")
    replay.press('Enter')
    page.wait_for_function("() => typeof window.releasePreviewResume === 'function'")
    expect(stop).to_be_focused()
    stop.press('Enter')
    expect(page.locator('#status')).to_have_text('Captured take stopped.')
    expect(replay).to_be_focused()
    page.evaluate('() => window.releasePreviewResume()')
    assert page.evaluate('window.monoNodes.length') == 0, 'Aborted preview scheduled stale audio'
    expect(page.locator('#take-status')).to_have_text('Take ready. 2 hits.')

    replay.press('Enter')
    expect(page.locator('#status')).to_have_text('Playing captured take.')
    graph = page.evaluate("""() => window.monoNodes.map(row => {
        const buf = row.node.buffer, pcm = buf.getChannelData(0);
        const offset = Math.round(row.offset * buf.sampleRate);
        return {channels: buf.numberOfChannels, pcm: Array.from(pcm.slice(offset, offset + 8), x => x * 32768),
                offset, at: row.at, loop: row.node.loop};
    })""")
    assert len(graph) == 2 and all(x['channels'] == 1 for x in graph)
    assert graph[0]['pcm'] == pcm[10:18] and graph[1]['pcm'] == pcm[106:114][::-1]
    assert graph[0]['offset'] == graph[1]['offset'] == 0
    assert not graph[0]['loop'] and graph[1]['loop']
    assert math.isclose(graph[1]['at'] - graph[0]['at'], 3, abs_tol=1e-8)
    page.locator('#audio').set_input_files(stereo_source)
    expect(page.locator('#file-info')).to_contain_text('16000 Hz · stereo')
    expect(page.locator('#take-status')).to_have_text('No take. 0 hits.')
    expect(replay).to_be_disabled()
    expect(stop).to_be_disabled()
    assert page.evaluate('window.monoNodes[1].stops.at(-1) === null'), 'WAV switch left a future hit scheduled'
    expect(page.locator('#status')).to_contain_text('WAV ready')


def exercise_delayed_transport_stop(page, source):
    page.reload()
    page.locator('#audio').set_input_files(source)
    expect(page.locator('#file-info')).to_contain_text('0.500 s')
    page.evaluate("""() => {
        const prototype = (window.AudioContext || window.webkitAudioContext).prototype;
        const resume = prototype.resume;
        prototype.resume = function (...args) {
            const resumed = resume.apply(this, args);
            prototype.resume = resume;
            return new Promise((resolve, reject) => {
                window.finishPendingResume = async () => {
                    // Keeping the browser's real resume honours normal user activation.
                    try { resolve(await resumed); } catch (error) { reject(error); }
                    await new Promise(resolve => setTimeout(resolve, 0));
                };
            });
        };
        window.sourceStarts = 0;
        const start = AudioBufferSourceNode.prototype.start;
        AudioBufferSourceNode.prototype.start = function (...args) {
            start.apply(this, args);
            window.sourceStarts++;
        };
    }""")
    play = page.get_by_role('button', name='Play loop')
    stop = page.get_by_role('button', name='Stop', exact=True)
    play.press('Enter')
    page.wait_for_function("() => typeof window.finishPendingResume === 'function'")
    expect(play).to_be_disabled()
    stop.press('Enter')
    expect(page.locator('#status')).to_have_text('Playback stopped.')
    page.evaluate('() => window.finishPendingResume()')
    assert page.evaluate('window.sourceStarts') == 0, 'Audio started after Stop cancelled the pending Play'
    assert page.locator('#status').inner_text() == 'Playback stopped.'
    expect(play).to_be_enabled()
    expect(stop).to_be_disabled()
    play.press('Enter')
    expect(page.locator('#status')).to_have_text('Playing loop.')
    assert page.evaluate('window.sourceStarts') == 1
    stop.press('Enter')
    expect(page.locator('#status')).to_have_text('Playback stopped.')


def exercise_file_read_order(page, temp, slow_source, rate):
    newest = temp / "newest.wav"
    samples = [(i % 2048 - 1200, 1000 - i % 1024) for i in range(3200)]
    newest_pcm = b"".join(struct.pack("<hh", left, right) for left, right in samples)
    with wave.open(str(newest), "wb") as file:
        file.setparams((2, 2, rate, 0, "NONE", "not compressed"))
        file.writeframes(newest_pcm)
    page.evaluate("""slowName => {
        const original = File.prototype.arrayBuffer;
        File.prototype.arrayBuffer = function (...args) {
            if (this.name !== slowName) return original.apply(this, args);
            const file = this;
            return new Promise((resolve, reject) => {
                window.finishSlowRead = async fail => {
                    delete window.finishSlowRead;
                    if (fail) reject(new Error('synthetic stale read failure'));
                    else {
                        try { resolve(await original.apply(file, args)); }
                        catch (error) { reject(error); }
                    }
                    // Observe the application after the pending continuation has run.
                    await new Promise(resolve => setTimeout(resolve, 0));
                };
            });
        };
        const start = AudioBufferSourceNode.prototype.start;
        AudioBufferSourceNode.prototype.start = function (...args) {
            start.apply(this, args);
            window.newestPlayed = Array.from({length: this.buffer.numberOfChannels}, (_, c) =>
                Array.from(this.buffer.getChannelData(c), sample => sample * 32768));
        };
    }""", slow_source.name)
    audio = page.locator('#audio')
    download = page.get_by_role('link', name='Save WAV')
    for fail in (False, True):
        # Keep the current source until a candidate has been validated.
        page.get_by_role('button', name='Prepare WAV').click()
        expect(download).to_be_visible()
        audio.set_input_files(slow_source)
        page.wait_for_function("() => typeof window.finishSlowRead === 'function'")
        expect(download).to_be_visible()
        expect(page.get_by_role('button', name='Play loop')).to_be_enabled()
        audio.set_input_files(newest)
        expect(page.locator('#file-info')).to_contain_text('0.200 s')
        expect(download).to_be_hidden()
        ready = page.locator('#status').inner_text()
        assert 'WAV ready' in ready
        page.evaluate("fail => window.finishSlowRead(fail)", fail)
        assert '0.200 s' in page.locator('#file-info').inner_text(), 'A stale WAV read replaced the newest file'
        assert page.locator('#status').inner_text() == ready, 'A stale WAV failure replaced the newest status'
        expect(page.locator('#start')).to_have_value('0')
        expect(page.locator('#end')).to_have_value('0.2')
        page.get_by_role('button', name='Play loop').click()
        expect(page.locator('#status')).to_have_text('Playing loop.')
        assert page.evaluate('window.newestPlayed') == [list(channel) for channel in zip(*samples)]
        page.get_by_role('button', name='Stop', exact=True).click()
        page.get_by_role('button', name='Prepare WAV').click()
        with page.expect_download() as save:
            download.click()
        path = temp / f'newest-read-{fail}.wav'
        save.value.save_as(path)
        with wave.open(str(path), "rb") as file:
            assert (file.getnchannels(), file.getsampwidth(), file.getframerate(), file.getnframes()) == (2, 2, rate, len(samples))
            assert file.readframes(len(samples)) == newest_pcm


def main():
    parser = ArgumentParser()
    parser.add_argument('--browser', choices=['chromium','firefox','webkit'], required=True)
    parser.add_argument('--executable')
    parser.add_argument('--screens', type=Path)
    args = parser.parse_args()
    manifest = json.loads((DOCS/'manifest.json').read_text())
    assert manifest['display']=='standalone' and manifest['start_url']=='/echoelai/'
    assert {i['sizes'] for i in manifest['icons']} >= {'192x192', '512x512'}
    with TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1',0),partial(LocalSite,directory=str(DOCS))) as site, sync_playwright() as pw:
        # WebKit upgrades same-origin requests to HTTPS under the published CSP.
        # Only the disposable loopback test server needs this self-signed certificate.
        use_tls = args.browser == 'webkit'
        if use_tls:
            key, cert = Path(tmp)/'key.pem', Path(tmp)/'cert.pem'
            subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1',
                            '-keyout',str(key),'-out',str(cert),'-subj','/CN=localhost',
                            '-addext','subjectAltName=IP:127.0.0.1'], check=True,stderr=subprocess.DEVNULL)
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(cert,key)
            site.socket = tls.wrap_socket(site.socket,server_side=True)
        Thread(target=site.serve_forever,daemon=True).start()
        host = ('https' if use_tls else 'http') + '://127.0.0.1:' + str(site.server_port)
        browser = getattr(pw,args.browser).launch(executable_path=args.executable)
        ctx = browser.new_context(ignore_https_errors=use_tls,viewport={'width':393,'height':852},locale='en-US',reduced_motion='reduce')
        page = ctx.new_page()
        page.set_default_timeout(15000)
        failures=[]
        page.on('pageerror',lambda error: failures.append(str(error)))
        page.on('response', lambda r: failures.append(str(r.status) + ' ' + r.url) if r.status>=400 else None)
        page.goto(host + '/')
        expect(page.get_by_role('link', name='Open music tools')).to_have_attribute('href','echoelai/')
        if args.screens: page.screenshot(path=str(args.screens/'mobile-home.png'))
        page.get_by_role('navigation',name='Main',exact=True).get_by_text('Shop').click()
        page.wait_for_url(host + '/shop.html')
        expect(page.locator('#web')).to_be_visible()
        expect(page.locator('link[rel=manifest]')).to_have_attribute('href','manifest.json')
        assert page.locator('main a[href^="https:"]').count()==0
        assert page.locator('#install').is_hidden()

        page.locator('main summary').click()
        expect(page.locator('#offline')).to_contain_text('offline')
        page.locator('main summary').click()
        for w,h in [(393,852),(1280,800),(320,620)]:
            page.set_viewport_size({'width':w,'height':h})
            assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
            if args.screens: page.screenshot(path=str(args.screens/f'shop-{w}.png'),full_page=True)
        for link in page.locator('main a').all():
            assert link.bounding_box()['height'] >= 48
        assert not failures, failures
        page.goto(host + '/echoelai/studio.html')
        expect_echoel_brand(page, '#open-zip')
        page.goto(host + '/echoelai/rehearsal.html')
        expect_echoel_brand(page, '#prepare')
        page.locator('#account').select_option('denied')
        page.locator('#prepare').click()
        expect(page.locator('#message')).to_contain_text('refused')
        page.locator('#account').select_option('existing')
        page.locator('#prepare').click()
        expect(page.locator('#start')).to_be_focused()
        page.keyboard.press('Enter')
        expect(page.locator('#message')).to_contain_text('No signal is being sent')
        expect(page.locator('#end')).to_be_focused()
        page.keyboard.press('Enter')
        expect(page.locator('#reset')).to_be_focused()
        page.keyboard.press('Enter')
        expect(page.locator('#platform')).to_be_focused()
        # A readable system fallback must not be reported as a loaded brand face.
        missing = browser.new_context(ignore_https_errors=use_tls, service_workers='block')
        missing.route('**/fonts/atkinson-*.woff2', lambda route: route.abort())
        no_fonts = missing.new_page()
        no_fonts.goto(host + '/echoelai/studio.html')
        expect(no_fonts.get_by_role('heading', level=1)).to_be_visible()
        assert brand_font_faces(no_fonts) == [False, False]
        missing.close()
        # The server is stopped. Neither intercepted routes nor an HTTP cache may fake this path.
        site.shutdown()
        site.server_close()
        if args.browser != 'webkit':
            ctx.set_offline(True)
        page.goto(host + manifest['start_url'])
        expect(page.get_by_role('heading', name='EchoelAI')).to_be_visible()
        expect(page.locator('#choices button').first).to_be_visible()
        if args.screens: page.screenshot(path=str(args.screens/'launcher.png'))
        page.goto(host + '/echoelai/studio.html')
        expect(page.locator('#open-zip')).to_be_visible()
        expect_echoel_brand(page, '#open-zip')
        exercise_wav_loop(page, host, Path(tmp))
        page.goto(host + '/echoelai/rehearsal.html')
        expect(page.locator('#prepare')).to_be_visible()
        expect_echoel_brand(page, '#prepare')
        page.goto(host + '/shop.html')
        expect(page.locator('#web')).to_be_visible()
        assert not failures,failures
        browser.close()
        print(args.browser,'shop, install metadata and offline launch, editor and rehearsal passed')

if __name__=='__main__':
    main()
