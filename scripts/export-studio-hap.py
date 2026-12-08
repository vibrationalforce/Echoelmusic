#!/usr/bin/env python3
"""Convert a local Studio stage video to Hap or Hap Alpha for desktop playback."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory


def probe(*args):
    command = ["ffprobe", "-v", "error", "-of", "json", *args]
    return json.loads(subprocess.check_output(command))


def export(source, destination, alpha):
    if not source.is_file() or destination.suffix.lower() != ".mov":
        raise ValueError("Provide an existing local video and a .mov destination.")
    if os.path.lexists(destination):
        raise FileExistsError(f"Destination already exists: {destination}")

    metadata = probe("-protocol_whitelist", "file", "-select_streams", "V:0",
                     "-show_streams", str(source))
    if not metadata["streams"]:
        raise ValueError("No playable video stream found.")
    video = metadata["streams"][0]
    if video["width"] % 4 or video["height"] % 4:
        raise ValueError("Hap requires width and height divisible by four. Choose a matching export size.")
    if video.get("color_transfer") in {"arib-std-b67", "smpte2084"}:
        raise ValueError("Export an SDR source before preparing a Hap handoff.")
    if alpha:
        formats = probe("-show_pixel_formats")["pixel_formats"]
        if not any(f["name"] == video.get("pix_fmt") and f["flags"]["alpha"] for f in formats):
            raise ValueError("Hap Alpha needs a source with an alpha channel.")

    # Encode beside the destination. A hard link publishes the finished file
    # atomically and preserves any destination created during the encode.
    with TemporaryDirectory(prefix=".studio-hap-", dir=destination.parent) as tmp:
        movie = Path(tmp) / "stage.mov"
        subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file",
            "-copyts", "-start_at_zero", "-i", str(source), "-map", f"0:{video['index']}",
            "-map", "0:a:0?", "-map_chapters", "-1", "-c:v", "hap",
            "-format", "hap_alpha" if alpha else "hap", "-fps_mode", "passthrough",
            "-c:a", "pcm_s24le", "-movflags", "+faststart", str(movie)
        ], check=True)
        os.link(movie, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--alpha", action="store_true", help="retain the input alpha channel (Hap Alpha)")
    args = parser.parse_args()
    try:
        export(args.source.absolute(), args.destination.absolute(), args.alpha)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Hap export failed: {error}")
