"""Decode the simulator's actual silent movies and check the isolated edit."""
from fractions import Fraction
import json
from pathlib import Path
import subprocess
import sys


def read_clip(path, length):
    info = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-show_streams', '-show_frames',
        '-show_entries', 'stream=codec_name,codec_type,width,height,time_base,duration_ts:frame=pts',
        '-of', 'json', str(path)
    ]))
    streams = info['streams']
    if len(streams) != 1 or streams[0]['codec_type'] != 'video':
        raise ValueError(f"{path.name} must be a silent single-track movie")
    track = streams[0]
    if (track['codec_name'], track['width'], track['height']) != ('h264', 480, 854):
        raise ValueError(f"{path.name} is not the vertical H.264 preview")
    tick = Fraction(track['time_base'])
    frames = info['frames']
    if len(frames) != length or tick * track['duration_ts'] != Fraction(length, 30):
        raise ValueError(f"{path.name} duration mismatch")
    for index, frame in enumerate(frames):
        if frame['pts'] * tick != Fraction(index, 30):
            raise ValueError(f"{path.name} bad presentation time at frame {index}")

    # Compare decoded pixels. MP4 container metadata and edit lists can differ.
    lines = subprocess.check_output([
        'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-i', str(path), '-map', '0:v:0',
        '-fps_mode', 'passthrough', '-f', 'framehash', '-hash', 'sha256', '-'
    ], text=True).splitlines()
    hashes = [line.rsplit(',', 1)[-1].strip() for line in lines if line and not line.startswith('#')]
    if len(hashes) != length or any(len(digest) != 64 for digest in hashes):
        raise ValueError(f"{path.name} decoded frame count mismatch")
    return hashes


def verify(root):
    original = read_clip(root / 'motion-original.mp4', 384)
    joined = read_clip(root / 'motion-guide.mp4', 384)
    isolated = read_clip(root / 'motion-shot-2.mp4', 96)
    if original[:96] != joined[:96] or original[192:] != joined[192:]:
        raise ValueError('Replacement changed pixels in a locked shot')
    if original[96:192] == joined[96:192]:
        raise ValueError('Replacement did not change the take')
    if joined[96:192] != isolated:
        raise ValueError('Standalone shot differs from the joined cut')
    print('Motion Guide passed. 864 frame timestamps, 288 locked frames, 96 replacement frames, no audio.')


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
