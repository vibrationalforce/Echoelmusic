"""Drive the built Mac application's render command using real document and audio files."""
import base64
import copy
import plistlib
import json
import math
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import wave


def check(executable, folder):
    song = folder / "Reference.echoel"
    media = song / "Media"
    media.mkdir(parents=True)
    count = 4800
    rate = 48000
    with wave.open(str(media / "stereo.wav"), "wb") as output:
        output.setparams((2, 2, rate, 0, "NONE", "not compressed"))
        input_frames = [(round(6000 * math.sin(2 * math.pi * 250 * i / rate)),
                         round(3000 * math.sin(2 * math.pi * 500 * i / rate))) for i in range(count)]
        output.writeframes(b"".join(struct.pack("<hh", *sides) for sides in input_frames))

    mixer = {"volumeDB": 0, "pan": 0, "isMuted": False, "isSoloed": False}
    media_id = "3ED10000-0000-4000-8000-000000000001"
    track = {"id": "7A000000-0000-4000-8000-000000000001", "name": "Stereo reference", "kind": "audio",
             "colorIndex": 0, "mixer": copy.copy(mixer), "clips": [], "placements": [], "slots": [],
             "regions": [{"id": "4E610000-0000-4000-8000-000000000001", "media": media_id,
                          "start": 960, "length": count, "offset": 0}]}
    project = {"name": "Mac reference", "formatVersion": 2, "tempo": 120, "timeSignature": {"numerator": 4, "denominator": 4},
               "master": mixer, "scenes": [], "tracks": [track],
               "media": [{"id": media_id, "name": "Stereo", "path": "Media/stereo.wav", "sampleRate": rate,
                          "frameCount": count}]}
    document = song / "project.json"
    output = folder / "mix.wav"

    def render():
        document.write_text(json.dumps(project))
        return subprocess.run([executable, "--render", song, output], capture_output=True, text=True)

    result = render()
    assert result.returncode == 0, result.stderr
    with wave.open(str(output), "rb") as audio:
        assert (audio.getnchannels(), audio.getframerate(), audio.getsampwidth()) == (2, rate, 3)
        frames = audio.getnframes()
        raw = audio.readframes(frames)
    samples = [int.from_bytes(raw[i:i + 3], "little", signed=True) for i in range(0, len(raw), 3)]
    offset = 24000  # one quarter at 120 BPM
    assert not any(samples[:2 * offset])
    for channel in (0, 1):
        # Compare the individual waveforms after the region's edge fades.
        reference = [pair[channel] for pair in input_frames[512:-512]]
        measured = samples[2 * (offset + 512) + channel:2 * (offset + count - 512):2]
        cross = sum(a * b for a, b in zip(reference, measured))
        scale = cross / sum(a * a for a in reference)
        residual = max(abs(a * scale - b) for a, b in zip(reference, measured))
        assert 100 < scale < 280 and residual < 5, (channel, scale, residual)
    assert not any(samples[2 * (offset + count + 512):])

    # Load a real system Audio Unit through the app entry, on the track and master separately.
    def code(text):
        return int.from_bytes(text.encode("ascii"), "big")

    # The built-in response is an offline insert, never an Audio Unit. A one-tap impulse
    # at half gain should halve both channels without shifting the first audible frame.
    ir = "3ED10000-0000-4000-8000-000000000002"
    impulse = media / "room.wav"
    with wave.open(str(impulse), "wb") as file:
        file.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        file.writeframes(struct.pack("<h", 16384) + bytes(510))
    project["media"].append(dict(id=ir, name="Room", path="Media/room.wav", sampleRate=rate, frameCount=256))
    state = plistlib.dumps({"impulseMedia": ir}, fmt=plistlib.FMT_BINARY)
    insert = dict(id="94000000-0000-4000-8000-000000000002", isBypassed=False,
                  state=base64.b64encode(state).decode("ascii"),
                  plugin=dict(type=code("aufx"), subtype=code("eIR1"), manufacturer=code("Echo"),
                              name="Convolution (Render)", manufacturerName="Echoelmusic"))
    track["inserts"] = [insert]
    result = render()
    assert result.returncode == 0, result.stderr
    with wave.open(str(output), "rb") as audio:
        assert audio.getsampwidth() == 3 and audio.getnchannels() == 2
        filtered = audio.readframes(offset + count)
    assert len(filtered) == 6 * (offset + count)
    assert max(abs(2 * int.from_bytes(filtered[n:n+3], "little", signed=True) - samples[n//3])
               for n in range(0, len(filtered), 3)) <= 6
    previous = output.read_bytes()
    # A replaced impulse with different length must not publish a dry render.
    with wave.open(str(impulse), "wb") as file:
        file.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        file.writeframes(bytes(1024))
    result = render()
    assert result.returncode != 0 and output.read_bytes() == previous
    insert["isBypassed"] = True
    assert render().returncode == 0
    with wave.open(str(output), "rb") as audio:
        assert audio.readframes(audio.getnframes()) == raw
    del track["inserts"]
    project["media"].pop()

    effect = dict(id="94000000-0000-4000-8000-000000000001", isBypassed=False,
                  plugin=dict(type=code("aufx"), subtype=code("hpas"), manufacturer=code("appl"),
                              name="AUHipass", manufacturerName="Apple"))
    for owner, field in ((track, "inserts"), (project, "masterInserts")):
        owner[field] = [effect]
        result = render()
        assert result.returncode == 0, result.stderr
        with wave.open(str(output), "rb") as audio:
            wet = audio.readframes(audio.getnframes())
        difference = max(abs(int.from_bytes(wet[n:n+3], "little", signed=True) -
                             int.from_bytes(raw[n:n+3], "little", signed=True))
                         for n in range(2*offset*3, 2*(offset+count)*3, 3))
        assert difference > 100, (field, difference)
        effect["isBypassed"] = True
        assert render().returncode == 0
        with wave.open(str(output), "rb") as audio:
            assert audio.readframes(audio.getnframes()) == raw
        effect["isBypassed"] = False
        del owner[field]
    track["inserts"] = [dict(effect, plugin=dict(effect["plugin"], manufacturer=code("NoAU")))]
    previous = output.read_bytes()
    result = render()
    assert result.returncode != 0 and output.read_bytes() == previous
    del track["inserts"]

    track["mixer"]["isMuted"] = True
    result = render()
    assert result.returncode == 0, result.stderr
    with wave.open(str(output), "rb") as audio:
        assert audio.getnframes() == frames and not any(audio.readframes(frames))
    previous = output.read_bytes()
    (media / "stereo.wav").unlink()
    result = render()
    assert result.returncode != 0 and output.read_bytes() == previous
    print(f"{frames} frames at 48 kHz; stereo timing, two frequencies, mute, and failed-export preservation passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        check(sys.argv[1], Path(work))
