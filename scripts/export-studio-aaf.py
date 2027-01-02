#!/usr/bin/env python3
"""Transfer a Studio Export Stems folder to and from a self-contained AAF.

Install the optional desktop dependency in a virtual environment:
    python -m pip install pyaaf2==1.7.1
    python scripts/export-studio-aaf.py pack "My song Stems" session.aaf
    python scripts/export-studio-aaf.py pack "My song Stems" session-2997df.aaf --fps 30000/1001 --drop-frame
    python scripts/export-studio-aaf.py unpack session.aaf restored-stems

Each numbered, equal-length 48 kHz/24-bit stereo WAV becomes two embedded mono
tracks. Their sample-positioned RIFF cues are preserved as markers and cuts.
Unpack restores contiguous channel pairs written by this adapter.
"""
import argparse
import os
from pathlib import Path
import re
import struct
import tempfile
from uuid import NAMESPACE_URL, uuid5
import wave

try:
    import aaf2
    from aaf2.cfb import ENDOFCHAIN
    from aaf2.exceptions import AAFError
except ModuleNotFoundError as exc:
    if exc.name != "aaf2":
        raise
    raise SystemExit("Install the optional desktop dependency with: python -m pip install pyaaf2==1.7.1") from exc


RATE = 48_000
BLOCK = 48_000
PRODUCT_ID = uuid5(NAMESPACE_URL, "urn:echoelmusic:desktop:stem-aaf:1")
STEM = re.compile(r"([0-9]{2,}) (.+)\.[Ww][Aa][Vv]")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def chunks(stream, end):
    while stream.tell() < end:
        header = stream.read(8)
        require(len(header) == 8, "Truncated RIFF chunk")
        kind, size = struct.unpack("<4sI", header)
        start = stream.tell()
        next_chunk = start + size + (size & 1)
        require(next_chunk <= end, "Invalid RIFF chunk length")
        yield kind, start, size
        stream.seek(next_chunk)


def wave_info(path):
    with wave.open(str(path), "rb") as audio:
        require((audio.getnchannels(), audio.getsampwidth(), audio.getframerate(), audio.getcomptype()) ==
                (2, 3, RATE, "NONE"), f"{path.name} requires 48 kHz stereo 24-bit PCM")
        frames = audio.getnframes()
        require(frames > 0, f"{path.name} is empty")
    positions, names = {}, {}
    with path.open("rb") as src:
        tag, span, form = struct.unpack("<4sI4s", src.read(12))
        require((tag, form) == (b"RIFF", b"WAVE") and span + 8 <= path.stat().st_size, "Invalid RIFF header")
        for kind, start, length in chunks(src, span + 8):
            if kind == b"cue ":
                require(length >= 4, "Truncated cue table")
                count, = struct.unpack("<I", src.read(4))
                require(length == 4 + count * 24, "Invalid cue table")
                for _ in range(count):
                    cue, _, target, part, block, frame = struct.unpack("<II4sIII", src.read(24))
                    require(target == b"data" and part == block == 0 and frame <= frames and cue not in positions,
                            "Unsupported WAV cue")
                    positions[cue] = frame
            elif kind == b"LIST" and length >= 4 and src.read(4) == b"adtl":
                for subkind, _, subsize in chunks(src, start + length):
                    if subkind == b"labl":
                        require(4 <= subsize <= 65540, "Invalid WAV label length")
                        cue, = struct.unpack("<I", src.read(4))
                        require(cue not in names, "Duplicate WAV label")
                        names[cue] = src.read(subsize - 4).rstrip(b"\0").decode("utf-8")
    require(names.keys() <= positions.keys(), "WAV label has no cue")
    return frames, sorted((frame, names.get(cue, "")) for cue, frame in positions.items())


def riff_chunk(tag, data):
    return tag + struct.pack("<I", len(data)) + data + (b"\0" if len(data) & 1 else b"")


def add_cues(path, cues):
    if not cues:
        return
    entries = bytearray(struct.pack("<I", len(cues)))
    labels = bytearray(b"adtl")
    for i, (frame, name) in enumerate(cues, 1):
        entries.extend(struct.pack("<II4sIII", i, frame, b"data", 0, 0, frame))
        labels.extend(riff_chunk(b"labl", struct.pack("<I", i) + name.encode("utf-8") + b"\0"))
    with path.open("rb+") as out:
        out.seek(0, 2)
        out.write(riff_chunk(b"cue ", entries))
        out.write(riff_chunk(b"LIST", labels))
        span = out.tell() - 8
        out.seek(4)
        out.write(struct.pack("<I", span))


def channel_bytes(stereo, channel):
    mono = bytearray(len(stereo) // 2)
    for byte in range(3):
        mono[byte::3] = stereo[3 * channel + byte::6]
    return mono


def interleave(left, right):
    require(len(left) == len(right) and len(left) % 3 == 0, "Invalid PCM channel lengths")
    result = bytearray(len(left) * 2)
    for byte in range(3):
        result[byte::6] = left[byte::3]
        result[3 + byte::6] = right[byte::3]
    return result


def split_wave(stem, left, right, expected):
    with wave.open(str(stem), "rb") as src, wave.open(str(left), "wb") as l, wave.open(str(right), "wb") as r:
        for dest in (l, r):
            dest.setparams((1, 3, RATE, 0, "NONE", "not compressed"))
        total = 0
        while pcm := src.readframes(BLOCK):
            require(len(pcm) % 6 == 0, "Truncated stereo samples")
            total += len(pcm) // 6
            l.writeframesraw(channel_bytes(pcm, 0))
            r.writeframesraw(channel_bytes(pcm, 1))
        require(total == expected, f"Truncated PCM in {stem.name}")


def safe_stem_name(name):
    require(name and name not in {".", ".."} and not any(c in '\\/\0' or ord(c) < 32 for c in name),
            "Invalid stem name")
    return name


def input_stems(folder):
    stems = []
    for path in folder.iterdir():
        if path.is_file() and path.suffix.lower() == ".wav":
            match = STEM.fullmatch(path.name)
            require(match, f"Expected an Export Stems filename such as 01 Keys.wav, got {path.name}")
            stems.append((int(match[1]), safe_stem_name(match[2]), path))
    stems.sort(key=lambda s: s[0])
    require(stems and [s[0] for s in stems] == list(range(1, len(stems) + 1)),
            "Expected one numbered WAV per stem, starting at 01")
    return stems


def pack(folder, output, title, fps, start, drop=False):
    require(not output.exists(), f"Output already exists: {output}")
    rates = {str(n): (n, 1, n) for n in (24, 25, 30, 48, 50, 60)}
    rates.update({"24000/1001": (24000, 1001, 24),
                  "30000/1001": (30000, 1001, 30),
                  "60000/1001": (60000, 1001, 60)})
    key = str(fps)
    require(key in rates and start >= 0, "Use a supported picture rate and a nonnegative start")
    require(not drop or key in ("30000/1001", "60000/1001"),
            "Drop-frame requires 30000/1001 or 60000/1001")
    numerator, denominator, nominal = rates[key]
    stems = input_stems(folder)
    frames, cues = wave_info(stems[0][2])
    for _, _, path in stems[1:]:
        require(wave_info(path) == (frames, cues), f"{path.name} differs in length or cues")
    cuts = sorted({0, frames, *(pos for pos, _ in cues)})
    with tempfile.TemporaryDirectory(dir=output.parent) as scratch:
        stage = Path(scratch)
        target = stage / "new.aaf"
        with aaf2.open(str(target), "w", extensions=False) as file:
            if file.cfb.difat_sector_count == 0:
                file.cfb.difat_sector_start = ENDOFCHAIN
            ident = file.header["IdentificationList"].value[0]
            ident["CompanyName"].value = "Echoelmusic desktop tools"
            ident["ProductName"].value = "Studio stem AAF adapter"
            ident["ProductID"].value = PRODUCT_ID
            ident["ProductVersionString"].value = "1.0"
            ident["ProductVersion"].value = dict(major=1, minor=0, tertiary=0, patchLevel=0, type="VersionPrivateBuild")
            ident["ToolkitVersion"].value = dict(major=1, minor=7, tertiary=1, patchLevel=0, type="VersionReleased")
            top = file.create.CompositionMob(title)
            top.usage = "Usage_TopLevel"
            file.content.mobs.append(top)
            sound_ids = set()
            for index, name, stem in stems:
                channels = [stage / f"Stem-{index:04d}-{side}.wav" for side in ("L", "R")]
                split_wave(stem, *channels, frames)
                for channel, (source, side) in enumerate(zip(channels, ("L", "R"))):
                    master = file.create.MasterMob(source.stem)
                    file.content.mobs.append(master)
                    master_slot = master.import_audio_essence(str(source), edit_rate=RATE)
                    master_slot.name = f"{name} {side}"
                    sound = top.create_sound_slot(RATE)
                    sound.name = master_slot.name
                    sound["PhysicalTrackNumber"].value = 2 * index - 1 + channel
                    sound_ids.add(sound.slot_id)
                    for a, b in zip(cuts, cuts[1:]):
                        sound.segment.components.append(master.create_source_clip(master_slot.slot_id, start=a, length=b-a))
                    sound.segment.length = frames
                    source.unlink()
            timecode = top.create_timeline_slot(f"{numerator}/{denominator}")
            timecode.name = "TC1"
            timecode["PhysicalTrackNumber"].value = 1
            divisor = RATE * denominator
            picture_frames = (frames * numerator + divisor - 1) // divisor
            timecode.segment = file.create.Timecode(nominal, drop=drop, length=picture_frames)
            timecode.segment.start = start
            if cues:
                slot = file.create.EventMobSlot(timecode.slot_id + 1, "Studio markers")
                slot.edit_rate = RATE
                slot["PhysicalTrackNumber"].value = 1
                slot["EventSlotOrigin"].value = 0
                slot.segment = file.create.Sequence(media_kind="DescriptiveMetadata")
                top.slots.append(slot)
                for pos, label in cues:
                    event = file.create.DescriptiveMarker()
                    event["Position"].value = pos
                    event["Comment"].value = label
                    event["DescribedSlots"].value = sound_ids
                    slot.segment.components.append(event)
        # Reserve the final name before publishing, including on volumes without hard links.
        with output.open("xb"):
            pass
        try:
            os.replace(target, output)
        except OSError:
            output.unlink(missing_ok=True)
            raise
    return len(stems), frames


def pcm_stream(slot, frames):
    require(slot.origin == 0 and slot.edit_rate == RATE and slot.segment.length == frames,
            "Unsupported track duration, rate, or origin")
    master, master_slot, pos = None, None, 0
    for clip in slot.segment.components:
        require(isinstance(clip, aaf2.components.SourceClip) and clip.start == pos and clip.length > 0,
                "The AAF contains non-contiguous or edited clips")
        if master is None:
            master, master_slot = clip.mob, clip.slot_id
        require(clip.mob.mob_id == master.mob_id and clip.slot_id == master_slot, "Multiple sources in one track")
        pos += clip.length
    require(master is not None and pos == frames, "Incomplete timeline")
    reference = master.slot_at(master_slot).segment
    require(reference.start == 0, "Offset master reference")
    source = reference.mob
    descriptor = source.descriptor
    require(source.essence is not None and descriptor["Channels"].value == 1 and
            descriptor["AudioSamplingRate"].value == RATE and descriptor["QuantizationBits"].value == 24 and
            descriptor.length == frames, "Expected embedded mono PCM")
    return source.essence.open("r")


def unpack(path, output):
    require(not output.exists(), f"Output already exists: {output}")
    with aaf2.open(str(path)) as file, tempfile.TemporaryDirectory(dir=output.parent) as scratch:
        require(any(str(i["ProductID"].value) == str(PRODUCT_ID) for i in file.header["IdentificationList"].value),
                "This command restores AAFs written by the Studio stem adapter")
        top, = file.content.toplevel()
        sounds = sorted((s for s in top.slots if s.media_kind == "Sound"), key=lambda s: s["PhysicalTrackNumber"].value)
        require(sounds and len(sounds) % 2 == 0, "Expected left/right pairs")
        cues = []
        for slot in (s for s in top.slots if s.media_kind == "DescriptiveMetadata"):
            require(slot.edit_rate == RATE, "Unsupported cue edit rate")
            for event in slot.segment.components:
                require(set(event["DescribedSlots"].value) == {s.slot_id for s in sounds}, "Partial-track marker")
                cues.append((event["Position"].value, event["Comment"].value))
        stage = Path(scratch) / "stems"
        stage.mkdir()
        frames = sounds[0].segment.length
        require(all(0 <= p <= frames for p, _ in cues), "Cue outside audio")
        for i in range(0, len(sounds), 2):
            l, r = sounds[i:i+2]
            require(l.name.endswith(" L") and r.name == l.name[:-2] + " R" and
                    [l["PhysicalTrackNumber"].value, r["PhysicalTrackNumber"].value] == [i+1, i+2], "Broken channel pairing")
            name = safe_stem_name(l.name[:-2])
            width = max(2, len(str(len(sounds)//2)))
            wav = stage / f"{i//2+1:0{width}d} {name}.wav"
            left, right = pcm_stream(l, frames), pcm_stream(r, frames)
            with wave.open(str(wav), "wb") as dest:
                dest.setparams((2, 3, RATE, frames, "NONE", "not compressed"))
                for offset in range(0, frames, BLOCK):
                    size = 3 * min(BLOCK, frames - offset)
                    a, b = left.read(size), right.read(size)
                    require(len(a) == len(b) == size, "Truncated embedded essence")
                    dest.writeframesraw(interleave(a, b))
                require(not left.read(1) and not right.read(1), "Unexpected trailing embedded data")
            add_cues(wav, cues)
        stage.rename(output)
    return len(sounds) // 2, frames


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    add = sub.add_parser("pack", help="Embed a complete Studio Export Stems folder")
    add.add_argument("folder", type=Path)
    add.add_argument("aaf", type=Path)
    add.add_argument("--title", help="AAF composition name (default: input folder)")
    add.add_argument("--fps", default="30", help="Picture rate (24/25/30/48/50/60, or 24000/1001, 30000/1001, 60000/1001)")
    add.add_argument("--drop-frame", action="store_true", help="Drop-frame numbering at 30000/1001 or 60000/1001")
    add.add_argument("--start-frame", type=int, default=0, help="Absolute picture frame index, not a timecode label")
    get = sub.add_parser("unpack", help="Restore paired stereo stems from this adapter's AAF")
    get.add_argument("aaf", type=Path)
    get.add_argument("folder", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "pack":
            count, length = pack(args.folder, args.aaf, args.title or args.folder.name, args.fps, args.start_frame, args.drop_frame)
        else:
            count, length = unpack(args.aaf, args.folder)
    except (OSError, ValueError, EOFError, AAFError, wave.Error, struct.error) as exc:
        parser.exit(1, f"studio_aaf: {exc}\n")
    print(f"{count} stereo stems, {length} sample frames per stem at {RATE} Hz")
