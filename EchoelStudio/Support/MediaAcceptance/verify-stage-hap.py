#!/usr/bin/env python3
"""Read the real final Director MP4 and its iOS stage handoff using independent FFmpeg decoders."""
from array import array
from fractions import Fraction
from pathlib import Path
import hashlib
import json
import math
import subprocess
import sys

root = Path(sys.argv[1])
original = root / "film-director.mp4"
movie = root / "film-stage/Show.mov"
sound = root / "film-stage/Soundtrack.wav"

def output(*args):
    return subprocess.check_output(args)

def metadata(path, select, frames=False):
    entries = "stream=codec_name,codec_tag_string,width,height,time_base,duration_ts,channels,sample_rate"
    if frames:
        entries += ":frame=best_effort_timestamp"
    return json.loads(output("ffprobe", "-v", "error", "-select_streams", select,
                             "-show_entries", entries, "-of", "json", str(path)))

def picture(movie):
    # Keep the two-second comparison bounded, including subtitles and motion.
    return output("ffmpeg", "-v", "error", "-i", str(movie), "-map", "0:v:0", "-fps_mode", "passthrough",
                  "-vf", "scale=96:54", "-pix_fmt", "rgb24", "-f", "rawvideo", "-")

def audio(path):
    pcm = array("f")
    pcm.frombytes(output("ffmpeg", "-v", "error", "-i", str(path), "-map", "0:a:0", "-ar", "48000",
                         "-ac", "2", "-f", "f32le", "-"))
    if sys.byteorder != "little":
        pcm.byteswap()
    return pcm

source = metadata(original, "v:0", True)
delivered = metadata(movie, "v:0", True)
s = source["streams"][0]
d = delivered["streams"][0]
assert d["codec_name"] == "hap" and d["codec_tag_string"] == "Hap1"
assert (s["width"], s["height"]) == (d["width"], d["height"]) == (1920, 1080)
def seconds(media):
    scale = Fraction(media["streams"][0]["time_base"])
    return [int(frame["best_effort_timestamp"]) * scale for frame in media["frames"]]
times = seconds(source)
assert len(times) > 1 and times == seconds(delivered)
assert int(d["duration_ts"]) * Fraction(d["time_base"]) == int(s["duration_ts"]) * Fraction(s["time_base"])
a, b = picture(original), picture(movie)
assert len(a) == len(b) == len(times)*96*54*3
error = sum(abs(x-y) for x,y in zip(a,b)) / len(a)
assert error < 10, ("RGB average error", error)
fmt = metadata(sound, "a:0")["streams"][0]
assert (fmt["codec_name"], fmt["channels"], fmt["sample_rate"]) == ("pcm_s24le", 2, "48000")
reference, result = audio(original), audio(sound)
total = len(result)//2
assert len(result) == int(fmt["duration_ts"])*2
# AAC decoders can expose a partial packet of padding at the end. Compare the full delivered timeline.
asset = json.loads(output("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", str(original)))
assert abs(total - round(float(asset["format"]["duration"])*48000)) <= 1
# Independent diagnostic ONLY: retain the original pass/fail contract below.
# When FFmpeg's AAC decoder returns fewer frames than AVAssetReader's PCM soundtrack,
# record the exact shortfall and whether the corresponding WAV tail is audible.
source_audio = metadata(original, "a:0")["streams"][0]
reference_frames = len(reference)//2
delta_frames = total-reference_frames
extra = result[len(reference):] if delta_frames > 0 else array("f")
observed = {
    "sourceAACRateHz": int(source_audio["sample_rate"]),
    "decodedReferenceFramesAt48k": reference_frames,
    "deliveredStereoWAVFramesAt48k": total,
    "decodedFrameShortfallAt48k": delta_frames,
    "shortfallMilliseconds": round(delta_frames/48, 4),
    "undecodedWAVTailPeak": max((abs(v) for v in extra), default=0.0),
    "undecodedWAVTailRMS": math.sqrt(sum(v*v for v in extra)/len(extra)) if extra else 0.0,
    "assetDurationSeconds": float(asset["format"]["duration"]),
}
print("STAGE_AUDIO_LENGTH_EVIDENCE " + json.dumps(observed, sort_keys=True), flush=True)
# Measured on CI (#588, 2026-12-08): the AAC track of the final MP4 ends 1.65 ms (79 frames at 48 kHz)
# before the 2.0 s video, and the delivered WAV carries exact digital silence over that gap. An AAC
# stream is cut in packets of 1024 source frames, so a shortfall is allowed up to ONE packet, and only
# while the WAV is silent where the decoder has no reference. A longer gap, or any sound in it, still fails.
packet_frames = math.ceil(1024 * 48000 / observed["sourceAACRateHz"])
assert delta_frames <= max(1, packet_frames), ("AAC reference shorter than one packet", observed)
assert observed["undecodedWAVTailPeak"] == 0.0, ("sound in the WAV where the AAC reference ends", observed)
compare = min(len(reference),len(result))//2*2
def correlation(channel):
    x = reference[channel:compare:2]
    y = result[channel:compare:2]
    ex = sum(i*i for i in x)
    ey = sum(i*i for i in y)
    assert min(ex,ey) > 1e-8, "The song mix must remain audible on both channels"
    return sum(i*j for i,j in zip(x,y)) / math.sqrt(ex*ey)
corr = [correlation(c) for c in (0,1)]
assert min(corr) > .99, ("zero-lag mix correlation", corr)
print(json.dumps({"source": original.name, "codec": "Hap1", "frames": len(times), "identicalPresentationTimes": True,
                  "meanRGBError": error, "pcm24StereoFrames": total, "zeroLagChannelCorrelation": corr,
                  "decodedRGBSHA256": hashlib.sha256(b).hexdigest()}, sort_keys=True))
