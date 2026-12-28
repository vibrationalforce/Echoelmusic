#!/usr/bin/env python3
"""Linux reference for EchoelCore decisions, not the Apple renderer or a device check.

From EchoelStudio with swiftc, ffmpeg (libx264), ffprobe and Python 3 on PATH:
    swift build --package-path Core
    python3 Support/MediaAcceptance/verify-music-clips.py
"""
from array import array
from fractions import Fraction
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def output(*args):
    return subprocess.check_output(args, timeout=90)


def ffmpeg(*args):
    return output("ffmpeg", "-v", "error", "-xerror", "-nostdin", "-threads", "2", *args)


def probe(path, section, fields, *options):
    data = output("ffprobe", "-v", "error", "-of", "json", *options, "-show_entries", f"{section}={fields}", path)
    return json.loads(data)[section + "s"]


def check(edit, i, root):
    # At 150 BPM a bar is 1.6 s. The camera starts one bar later than the mix.
    # A dot and tone coincide on each drop, one bar into each nine-bar cut.
    assert abs(edit["fileStart"] - i * 16) < 1e-8
    assert abs(edit["songStart"] - (i * 16 + 1.6)) < 1e-8
    assert abs(edit["seconds"] - 14.4) < 1e-8
    assert (edit["width"], edit["height"]) == (1080, 1920)
    movie = root / f"{i}.mp4"
    ffmpeg("-ss", str(edit["fileStart"]), "-i", root / "camera.mkv",
           "-ss", str(edit["songStart"]), "-i", root / "mix.wav", "-t", str(edit["seconds"]),
           "-map", "0:v", "-map", "1:a", "-vf", f"scale={edit['width']}:{edit['height']}",
           "-c:v", "libx264", "-threads:v", "2", "-preset", "ultrafast", "-c:a", "aac", "-ac", "2", movie)
    video, audio = probe(movie, "stream", "codec_name,width,height,channels,sample_rate,avg_frame_rate,duration,time_base")
    assert video["codec_name"] == "h264" and Fraction(video["avg_frame_rate"]) == 30
    assert (video["width"], video["height"]) == (1080, 1920)
    assert (audio["codec_name"], audio["channels"], audio["sample_rate"]) == ("aac", 2, "48000")
    assert all(abs(float(s["duration"]) - 14.4) < 1 / 48000 for s in (video, audio))
    stamps = probe(movie, "frame", "best_effort_timestamp", "-select_streams", "v:0", "-threads", "2")
    clock = Fraction(video["time_base"])
    assert [int(f["best_effort_timestamp"]) * clock for f in stamps] == [Fraction(t, 30) for t in range(432)]
    pixels = ffmpeg("-i", movie, "-vf", "crop=2:2,format=gray", "-fps_mode", "passthrough", "-f", "rawvideo", "-")
    assert len(pixels) == 432 * 4 and [j for j, p in enumerate(pixels[::4]) if p > 128] == [48]
    pcm = array("h", ffmpeg("-i", movie, "-map", "0:a", "-f", "s16le", "-"))
    if sys.byteorder == "big":
        pcm.byteswap()
    assert len(pcm) % 2 == 0 and 691200 <= len(pcm) // 2 < 691200 + 1024  # AAC tail padding.
    for channel in (pcm[0::2], pcm[1::2]):
        audible = [j for j, sample in enumerate(channel) if abs(sample) > 4000]
        assert abs(audible[0] - 76800) < 48 and abs(audible[-1] - 78400) < 48
    for fmt in ("srt", "vtt"):
        path = root / f"{i}.{fmt}"
        path.write_text(edit[fmt], encoding="utf-8")
        cue, = probe(path, "packet", "pts_time,duration_time")
        assert (float(cue["pts_time"]), float(cue["duration_time"])) == (1.6, 0.4)
        assert edit[fmt].strip().endswith(f"Take {i}")
    print(f"Clip {i+1}: 432 frames, {len(pcm) // 2} PCM samples per channel, picture, audio and both captions aligned at 1.6 s")


if not __debug__:
    raise SystemExit("Run without -O so media assertions are active.")
here = Path(__file__).resolve().parent
build = here.parents[1] / "Core/.build/debug"
with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    binary = root / "planner"
    output("swiftc", "-parse-as-library", "-I", build / "Modules", here / "MusicClipReference.swift",
           *sorted((build / "EchoelCore.build").glob("*.swift.o")), "-Xlinker", "--allow-shlib-undefined", "-o", binary)
    edits = json.loads(output(binary))
    assert len(edits) == 3
    ffmpeg("-f", "lavfi", "-i", "color=black:s=108x192:r=30:d=48",
           "-vf", "drawbox=x=50:y=92:w=8:h=8:color=white:t=fill:enable='eq(mod(n,480),48)'", "-c:v", "ffv1", root / "camera.mkv")
    ffmpeg("-f", "lavfi", "-i", "aevalsrc='0.5*sin(2*PI*1000*t)*lt(mod(n+614400,768000),1600)':s=48000:d=50",
           "-c:a", "pcm_s16le", root / "mix.wav")
    for number, edit in enumerate(edits):
        check(edit, number, root)
