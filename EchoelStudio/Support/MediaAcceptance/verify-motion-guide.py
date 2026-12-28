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


def check_camera(base, tracked):
    """Measure horizontal pan in decoded luminance, independent of Swift pose math."""
    indices = [0, 36, 42, 47, 48, 49, 54, 60, 95]
    width, height = 480, 854
    size = width * height

    def samples(path):
        select = '+'.join(f'eq(n\\,{n})' for n in indices)
        raw = subprocess.check_output([
            'ffmpeg', '-nostdin', '-v', 'error', '-xerror', '-i', str(path),
            '-vf', f'select={select},format=gray', '-fps_mode', 'passthrough',
            '-f', 'rawvideo', '-'
        ])
        if len(raw) != len(indices) * size:
            raise ValueError(f'{path.name} missing camera samples')
        return [raw[i:i+size] for i in range(0, len(raw), size)]

    # Avoid the crop edges. A one-frame error at the peak is 3.24 pixels.
    region = [y * width + x for y in range(185, 680, 4) for x in range(80, 400, 4)]
    for frame, before, after in zip(indices, samples(base), samples(tracked)):
        def loss(dx):
            return sum(abs(before[i] - after[i + dx]) for i in region)

        measured = min(range(-45, 46), key=loss)
        expected = -128 * 0.65 * 0.78 * (width / 800) * max(0, 1 - abs(frame - 48) / 12)
        if abs(measured - expected) > 1.5:
            raise ValueError(f'frame {frame}: camera shifted {measured} px, expected {expected:.2f} px')


def verify(root):
    original = read_clip(root / 'motion-original.mp4', 384)
    joined = read_clip(root / 'motion-guide.mp4', 384)
    isolated = read_clip(root / 'motion-shot-2.mp4', 96)
    read_clip(root / 'motion-path-2.mp4', 96)
    if original[:96] != joined[:96] or original[192:] != joined[192:]:
        raise ValueError('Replacement changed pixels in a locked shot')
    if original[96:192] == joined[96:192]:
        raise ValueError('Replacement did not change the take')
    if joined[96:192] != isolated:
        raise ValueError('Standalone shot differs from the joined cut')
    check_camera(root / 'motion-shot-2.mp4', root / 'motion-path-2.mp4')
    print('Motion Guide passed. 960 frame timestamps, 288 locked frames, nine pan checks, no audio.')


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
