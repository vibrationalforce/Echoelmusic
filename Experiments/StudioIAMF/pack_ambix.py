#!/usr/bin/env python3
"""Pack one 48 kHz first-order ACN/SN3D PCM WAVE as lossless IAMF, off-device."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


def run(program, *options):
    return subprocess.run([program, "-v", "error", *map(str, options)], check=True,
                          stdout=subprocess.PIPE, text=True).stdout


def inspect(path, *sections):
    return json.loads(run("ffprobe", *sections, "-of", "json", path))


def component_map():
    # Address input slots by number. A generic WAVE speaker mask cannot identify AmbiX axes.
    filters = [f"[0:a:0]pan=mono|c0=c{n}[acn{n}]" for n in range(4)]
    args = ["-filter_complex", ";".join(filters)]
    for n in range(4):
        args.extend(["-map", f"[acn{n}]"])
    return args


def fingerprints(path, mapping):
    rows = run("ffmpeg", "-nostdin", "-xerror", "-i", path, *mapping, "-c:a", "pcm_s32le",
               "-f", "streamhash", "-hash", "sha256", "-").splitlines()
    if len(rows) != 4:
        raise ValueError("Expected four decoded components")
    return rows


def pack(source, destination):
    if destination.exists():
        raise ValueError(f"Output already exists: {destination}")
    suffix = destination.suffix.lower()
    if suffix not in (".iamf", ".mp4"):
        raise ValueError("Choose an .iamf bitstream or an IAMF .mp4 output file")
    info = inspect(source, "-show_format", "-show_streams")
    streams = info["streams"]
    if (info["format"]["format_name"] != "wav" or len(streams) != 1
            or streams[0].get("codec_name") not in ("pcm_s16le", "pcm_s24le")
            or streams[0].get("sample_rate") != "48000" or streams[0].get("channels") != 4
            or int(streams[0].get("duration_ts") or 0) <= 0):
        raise ValueError("Input must be a nonempty four-channel 48 kHz 16/24-bit PCM WAVE in ACN/SN3D order")

    with tempfile.TemporaryDirectory(dir=destination.parent) as work:
        candidate = Path(work) / ("candidate" + suffix)
        container_options = ["-strict", "experimental"] if suffix == ".mp4" else []
        stream_ids = [item for n in range(4) for item in ("-streamid", f"{n}:{n}")]
        run("ffmpeg", "-nostdin", "-xerror", "-i", source, *component_map(), *stream_ids,
            "-c:a", "flac", "-frame_size", "960",
            "-stream_group", "type=iamf_audio_element:id=0:st=0:st=1:st=2:st=3:audio_element_type=scene,"
            "layer=ch_layout=ambisonic 1:ambisonics_mode=mono",
            "-stream_group", "type=iamf_mix_presentation:id=0:stg=0:annotations=en=EchoelStudio,"
            "submix=parameter_id=100:parameter_rate=48000|element=stg=0:parameter_id=101:"
            "parameter_rate=48000:annotations=en=EchoelStudio|layout=sound_system=stereo",
            *container_options, candidate)
        groups = inspect(candidate, "-show_stream_groups")["stream_groups"]
        if len(groups) != 2 or [g["type"] for g in groups] != ["IAMF Audio Element", "IAMF Mix Presentation"]:
            raise ValueError("Missing IAMF audio element or mix presentation")
        element = groups[0]["components"][0]
        if (groups[0]["nb_streams"] != 4 or element["audio_element_type"] != 1
                or element["subcomponents"][0].get("channel_layout") != "ambisonic 1"):
            raise ValueError("The output does not declare a four-stream first-order scene")
        if fingerprints(source, component_map()) != fingerprints(candidate, ["-map", "0:a"]):
            raise ValueError("Decoded PCM differs in channel order, length or samples")
        # Same-volume publication is atomic and will never overwrite another export.
        os.link(candidate, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--acn-sn3d", action="store_true", required=True,
                        help="confirm that the input contains AmbiX W,Y,Z,X in that order")
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    options = parser.parse_args()
    try:
        pack(options.source.resolve(), options.destination.absolute())
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, IndexError) as problem:
        parser.exit(1, f"Export failed: {problem}\n")
    print(f"Verified all four decoded PCM channels: {options.destination}")
