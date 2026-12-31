#!/usr/bin/env python3
"""Render a trusted local Echoelmusic lesson to a vertical MP4. No publishing."""
import argparse
import base64
import json
import math
import os
import shutil
import subprocess
import struct
import tempfile
import wave
from contextlib import contextmanager
from fractions import Fraction
from pathlib import Path
from urllib.parse import unquote, urlsplit

SECONDS = Fraction(8 * 4 * 60, 150)
RATE, FPS = 48000, 30
FRAMES, SAMPLES = int(SECONDS * FPS), int(SECONDS * RATE)


def stamp(ms):
    minutes, sub = divmod(ms, 60000)
    seconds, millis = divmod(sub, 1000)
    return f"00:{minutes:02d}:{seconds:02d},{millis:03d}"


def captions(cues):
    """Emit plain SRT. Validate after rounding to the file's millisecond grid."""
    if not isinstance(cues, list) or not cues:
        raise ValueError("Missing caption cues")
    chunks, previous = [], 0
    for i, cue in enumerate(cues, 1):
        times = [cue.get(k) for k in ("start", "end")]
        if not all(type(t) in (float, int) and math.isfinite(t) for t in times):
            raise ValueError(f"Invalid timestamps for cue {i}")
        start, end = [round(t * 1000) for t in times]
        text = cue.get("text")
        if not previous <= start < end <= SECONDS * 1000:
            raise ValueError(f"Overlapping or out-of-range cue {i}")
        if not isinstance(text, str) or not text.strip() or "-->" in text:
            raise ValueError(f"Invalid caption {i}")
        text = " ".join(text.split())
        chunks.append(f"{i}\n{stamp(start)} --> {stamp(end)}\n{text}\n\n")
        previous = end
    return "".join(chunks)


def read_wav(path):
    """Read only linear PCM from a regular WAV. Never hand input URLs to FFmpeg."""
    if not path.is_file():
        raise ValueError("Expected a local WAV")
    with wave.open(str(path), "rb") as wav:
        channels, size, rate, count = wav.getparams()[:4]
        if (channels not in (1, 2) or size != 2 or not 8000 <= rate <= 192000
                or not 0 < count <= rate * SECONDS):
            raise ValueError("Expected 16-bit mono/stereo PCM WAV, 8–192 kHz, up to 12.8 s")
        samples = wav.readframes(count)
        if len(samples) != channels * 2 * count:
            raise ValueError("Truncated WAV")
    return samples, rate, channels


def lesson_input(path):
    samples, rate, channels = read_wav(path)
    if rate != RATE or len(samples) != 2 * channels * SAMPLES:
        raise ValueError("Source must be exactly 12.8 s at 48000 Hz")
    if channels == 2:
        mono = bytearray(SAMPLES * 2)
        for i, (left, right) in enumerate(struct.iter_unpack("<hh", samples)):
            struct.pack_into("<h", mono, i * 2, round((left + right) / 2))
        samples = mono
    return base64.b64encode(samples).decode("ascii")


def voice_input(path, work):
    samples, rate, channels = read_wav(path)
    raw = work / "voice.s16"
    raw.write_bytes(samples)
    return pcm_input(raw, rate, channels)


def pcm_input(path, rate, channels):
    return ["-protocol_whitelist", "file", "-f", "s16le", "-ar", str(rate),
            "-ac", str(channels), "-i", str(path)]


def verify(movie, width):
    """Decode both tracks and compare each presentation time on the same origin."""
    probe = subprocess.run([
        "ffprobe", "-v", "error", "-protocol_whitelist", "file",
        "-show_entries", "stream=index,codec_name,width,height,pix_fmt,sample_rate,channels,"
        "time_base,duration_ts:frame=stream_index,pts,nb_samples",
        "-of", "json", str(movie)
    ], capture_output=True, check=True, timeout=120)
    data = json.loads(probe.stdout)
    if probe.stderr or len(data["streams"]) != 2:
        raise ValueError("Unexpected streams or decode failure")
    v, a = data["streams"]
    if ((v["codec_name"], v["pix_fmt"], v["width"], v["height"]) !=
            ("h264", "yuv420p", width, width * 16 // 9)
            or (a["codec_name"], int(a["sample_rate"]), a["channels"]) != ("aac", RATE, 1)):
        raise ValueError("Unexpected format")
    for track, rate, total in ((v, FPS, FRAMES), (a, RATE, SAMPLES)):
        scale = Fraction(track["time_base"])
        position = 0
        for frame in data["frames"]:
            if frame["stream_index"] == track["index"]:
                if frame["pts"] * scale * rate != position:
                    raise ValueError(f"Discontinuous timestamps in {track['codec_name']}")
                position += frame["nb_samples"] if track is a else 1
        if position != total or track["duration_ts"] * scale != SECONDS:
            raise ValueError(f"Incorrect duration in {track['codec_name']}")


def encode(work, width, audio, frames, voice=None):
    if len(audio) != 2 * SAMPLES:
        raise ValueError("Incorrect PCM sample count")
    song = work / "song.s16"
    song.write_bytes(audio)
    sources = pcm_input(song, RATE, 1)
    mix = "[1:a]"
    if voice:
        sources.extend(voice_input(voice, work))
        mix = (f"[2:a]aresample={RATE},aformat=channel_layouts=mono[n];"
               "[1:a][n]amix=inputs=2:duration=first:weights='0.4 0.7':normalize=0,")
    mix += "alimiter=limit=0.82:level=false:latency=true[a]"
    movie = work / "draft.mp4"
    command = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-xerror", "-nostdin", "-n",
        "-protocol_whitelist", "pipe", "-f", "image2pipe", "-framerate", str(FPS),
        "-i", "pipe:0", *sources, "-filter_complex", mix, "-map", "0:v:0", "-map", "[a]",
        "-c:v", "libx264", "-threads", "4", "-crf", "16", "-preset", "veryfast",
        "-vf", "scale=out_range=tv:out_color_matrix=bt709,format=yuv420p", "-color_range", "tv",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k", "-ar", str(RATE),
        "-ac", "1", "-movflags", "+faststart", str(movie)
    ]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as encoder:
        try:
            for image in frames:
                encoder.stdin.write(image)
            encoder.stdin.close()
            if encoder.wait(timeout=120):
                raise ValueError("FFmpeg export failed")
        finally:
            if encoder.poll() is None:
                encoder.kill()
    verify(movie, width)
    return movie


def images(data_urls):
    for index, url in enumerate(data_urls):
        prefix, _, data = url.partition(",")
        if prefix not in ("data:image/png;base64", "data:image/jpeg;base64"):
            raise ValueError(f"Expected PNG or JPEG frame at {index}")
        yield base64.b64decode(data, validate=True)


@contextmanager
def chromium_source(html, width, source):
    from playwright.sync_api import sync_playwright

    html = html.resolve()
    errors = []

    def local_only(route):
        url = urlsplit(route.request.url)
        if (url.scheme == "file" and not url.netloc and
                Path(unquote(url.path)).resolve().is_relative_to(html.parent)):
            route.continue_()
        else:
            errors.append("Non-local resource requested")
            route.abort()

    with sync_playwright() as pw:
        executable = os.getenv("CHROMIUM")
        if not executable and not Path(pw.chromium.executable_path).exists():
            executable = shutil.which("chromium")
        browser = pw.chromium.launch(executable_path=executable)
        ctx = browser.new_context(offline=True, service_workers="block", accept_downloads=False)
        ctx.route("**/*", local_only)
        ctx.route_web_socket("**/*", lambda ws: ws.close())
        page = ctx.new_page()
        page.on("pageerror", lambda exc: errors.append(str(exc)))
        page.goto(html.as_uri())
        page.evaluate("() => document.fonts.ready.then(() => true)")
        if errors:
            raise ValueError(errors[0])
        if source:
            page.evaluate("pcm => {window.EchoelLab.setSource(pcm)}", source)
        cues = page.evaluate("window.EchoelLab.cues")
        pcm = page.evaluate("([t,r]) => window.EchoelLab.renderAudio(t,r)", [float(SECONDS), RATE])
        frames = (page.evaluate("([t,w,h]) => window.EchoelLab.renderFrame(t,w,h)",
                                [index / FPS, width, width * 16 // 9]) for index in range(FRAMES))
        yield cues, pcm, frames
        browser.close()
        if errors:
            raise ValueError(errors[0])


# Use the exact same local scene in environments without a browser. Respect stdout
# backpressure so the entire 1080p movie never accumulates in memory.
NODE_SOURCE = r"""
const {createCanvas} = require('@napi-rs/canvas');
const {once} = require('node:events');
const [duration, rate, count, fps, width] = process.argv.slice(1).map(Number);
global.document = {createElement: tag => {
    if (tag !== 'canvas') throw Error('Expected canvas');
    return createCanvas(1,1);
}};
global.EchoelSound = require('./sound.js');
const lab = require('./scene.js');
const source = require('node:fs').readFileSync(0, 'ascii');
if (source) lab.setSource(source);
async function line(value) {
    if (!process.stdout.write(value + '\n')) await once(process.stdout, 'drain');
}
(async () => {
    await line(JSON.stringify(lab.cues));
    await line(lab.renderAudio(duration, rate));
    for (let i=0; i<count; i++) await line(lab.renderFrame(i/fps, width, width*16/9));
})().catch(err => {console.error(err); process.exitCode = 1});
"""


@contextmanager
def node_source(width, source):
    args = ["node", "-e", NODE_SOURCE, str(float(SECONDS)), str(RATE), str(FRAMES), str(FPS), str(width)]
    with subprocess.Popen(args, cwd=Path(__file__).resolve().parent, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE,
                          text=True, encoding="utf-8") as node:
        try:
            if source:
                node.stdin.write(source)
            node.stdin.close()
            cues = json.loads(node.stdout.readline())
            pcm = node.stdout.readline().strip()
            yield cues, pcm, (line.strip() for line in node.stdout)
            if node.wait(timeout=15):
                raise ValueError("Canvas renderer failed")
        finally:
            if node.poll() is None:
                node.kill()


def render(output, width=1080, voice=None, srt=False, html=None, node=False, source=None):
    if width not in (540, 1080) or output.suffix.lower() != ".mp4":
        raise ValueError("Expected an MP4 destination and width 540 or 1080")
    if node and html is not None:
        raise ValueError("--node renders only the bundled scene")
    html = html or Path(__file__).with_name("index.html")
    if not node and not html.is_file():
        raise ValueError("Expected a local HTML file")
    output = output.absolute()
    sidecar = output.with_suffix(".srt")
    if os.path.lexists(output) or (srt and os.path.lexists(sidecar)):
        raise FileExistsError("Output already exists")

    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        work = Path(temp)
        pcm_in = lesson_input(source) if source else None
        renderer = node_source(width, pcm_in) if node else chromium_source(html, width, pcm_in)
        with renderer as (cues, pcm, frames):
            if srt:
                (work / "draft.srt").write_text(captions(cues), encoding="utf-8")
            movie = encode(work, width, base64.b64decode(pcm, validate=True), images(frames), voice)
        # Atomic, no-clobber publication in the destination directory after both checks.
        if srt:
            os.link(work / "draft.srt", sidecar)
        try:
            os.link(movie, output)
        except OSError:
            if srt and (work / "draft.srt").samefile(sidecar):
                sidecar.unlink()
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--html", type=Path, help="Local lesson for Chromium (default: index.html)")
    mode.add_argument("--node", action="store_true", help="Use Node and @napi-rs/canvas instead of Chromium")
    parser.add_argument("--width", type=int, choices=[540, 1080], default=1080)
    parser.add_argument("--source", type=Path, help="Local 16-bit mono/stereo PCM WAV, exactly 12.8 s at 48 kHz")
    parser.add_argument("--voice", type=Path, help="Local 16-bit mono/stereo PCM WAV up to 12.8 s")
    parser.add_argument("--srt", action="store_true", help="Write an adjacent SRT from the lesson cues")
    args = parser.parse_args()
    render(**vars(args))
    print(f"Verified {args.output} · {FRAMES} frames · {SAMPLES} samples · {float(SECONDS)} s")
