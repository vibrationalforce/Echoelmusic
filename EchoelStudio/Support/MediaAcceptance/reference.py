"""Independent FFmpeg readback of files produced by Studio's Apple exporters."""
import array
import hashlib
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import sys

WIDTH, HEIGHT, SIZE, FRAMES = 240, 160, 240, 60
CUES = (12, 36)
STEM_TONES = (223, 389, 577, 811)
LEFT, RIGHT = (65, 185, 69), (235, 174, 65)
# Twenty-four patches give the analyzer dark, gray and colored material, below the clipping rail.
PATCHES = [(32 + col * 14 + row * 8, 30 + row * 23 + col * 7, 26 + ((col + row) % 6) * 16)
           for row in range(4) for col in range(6)]


def run(*args, data=None, cwd=None):
    return subprocess.run(args, input=data, cwd=cwd, stdout=subprocess.PIPE, check=True).stdout


def ff(*args, data=None):
    return run('ffmpeg', '-nostdin', '-v', 'error', '-y', *map(str, args), data=data)


def checked(condition, why):
    if not condition:
        raise ValueError(why)


def prepare(root):
    prepare_impulses(root)
    for i, frequency in enumerate(STEM_TONES):
        start = i / 8
        left = f'if(gte(t,{start}),0.08*sin(2*PI*{frequency}*(t-{start})),0)'
        right = f'if(gte(t,{start}),0.04*sin(2*PI*{frequency + 64}*(t-{start})),0)'
        ff('-f', 'lavfi', '-i', f"aevalsrc='{left}|{right}':s=48000:d=1",
           '-c:a', 'pcm_s24le', root / f'input-{i}.wav')
    for name, brighter in [('source', False), ('target', True)]:
        row_bytes = []
        for row in range(4):
            strip = bytearray()
            for patch in PATCHES[row * 6:row * 6 + 6]:
                color = bytes(round(channel * 1.27 + 6) if brighter else channel for channel in patch)
                strip.extend(color * 40)
            row_bytes.append(bytes(strip) * 40)
        normal = b''.join(row_bytes)
        on = bytearray(normal)
        for y in range(32):
            start = y * WIDTH * 3
            on[start:start + 40 * 3] = bytes([220, 220, 220]) * 40
        data = b''.join(on if any(c <= i < c + 3 for c in CUES) else normal for i in range(FRAMES))
        ff('-f', 'rawvideo', '-pixel_format', 'rgb24', '-video_size', f'{WIDTH}x{HEIGHT}', '-framerate', 30,
           '-i', 'pipe:0', '-an', '-vf', 'scale=out_color_matrix=bt709,format=yuv420p', '-c:v', 'libx264',
           '-crf', 12, '-color_primaries', 'bt709', '-color_trc', 'iec61966-2-1', '-colorspace', 'bt709',
           root / (name + '.mp4'), data=data)
    # Each yaw marker spans a quadrant centered on its own meridian. Distinct poles and
    # background bands prevent an accidental chart, reflection or 90° rotation from passing.
    row = bytes((50, 40, 100)) * 40 + bytes(LEFT) * 80 + bytes((40, 90, 200)) * 80 + bytes(RIGHT) * 80 + bytes((50, 40, 100)) * 40
    panorama = bytes([226, 226, 226]) * (320 * 20) + row * 120 + bytes([22, 24, 25]) * (320 * 20)
    ff('-f', 'rawvideo', '-pixel_format', 'rgb24', '-video_size', '320x160', '-framerate', 30,
       '-i', 'pipe:0', '-an', '-vf', 'scale=out_color_matrix=bt709,format=yuv420p', '-c:v', 'libx264',
       '-crf', 12, '-color_primaries', 'bt709', '-color_trc', 'iec61966-2-1', '-colorspace', 'bt709',
       root / 'panorama.mp4', data=panorama * FRAMES)


def metadata(path):
    return json.loads(run('ffprobe', '-v', 'error', '-count_frames', '-show_streams', '-of', 'json', str(path)))['streams']


def audio_format(audio):
    # The exporter promises AAC with the song mix. Apple's export preset chooses its encoded
    # sample rate. Measure that rate so picture/audio offsets are in the encoded stream's clock.
    info = {'codec': audio['codec_name'], 'channels': audio['channels'], 'sample_rate_hz': int(audio['sample_rate']),
            'stream_start_seconds': float(audio.get('start_time', 0))}
    checked(info['codec'] == 'aac' and info['channels'] == 2 and info['sample_rate_hz'] > 0,
            f'expected stereo AAC, observed {info}')
    return info


def rgb(path, size=SIZE):
    return ff('-i', path, '-map', '0:v:0', '-vf', f'scale={size}:{size}', '-fps_mode', 'passthrough',
              '-pix_fmt', 'rgb24', '-f', 'rawvideo', 'pipe:1')


def color(movie, frame, x, y):
    # Average an interior neighborhood, away from the chroma reconstruction at patch boundaries.
    channels = [0, 0, 0]
    for dy in range(-1, 2):
        for dx in range(-1, 2):
            pos = ((frame * SIZE + y + dy) * SIZE + x + dx) * 3
            for c in range(3):
                channels[c] += movie[pos + c]
    return tuple(value / 9 for value in channels)


def patch_values(movie):
    return [color(movie, 24, 20 + c * 40, 60 + r * 40) for r in range(4) for c in range(6)]


def clamp(n):
    return max(0.0, min(1.0, n))


def grade(rgb_value, g):
    x = [c / 255 for c in rgb_value]
    exposure, temperature, tint = (g[k] for k in ['exposure', 'temperature', 'tint'])
    def linear(c):
        return c / 12.92 if c <= .04045 else ((c + .055) / 1.055) ** 2.4
    def encoded(c):
        return 12.92 * c if c <= .0031308 else 1.055 * c ** (1 / 2.4) - .055
    gains = [exposure + temperature + tint / 2, exposure - tint, exposure - temperature + tint / 2]
    x = [encoded(min(1, linear(c) * 2 ** gain)) for c, gain in zip(x, gains)]
    x = [clamp(.46 + (c - .46) * g['contrast']) for c in x]
    def luma(values):
        return sum(c * w for c, w in zip(values, (.2126, .7152, .0722)))
    light = luma(x)
    x = [clamp(light + (c - light) * g['saturation']) for c in x]
    light = luma(x)
    base, power = max(0, light + g['lift'] * (1 - light)), 1 / g['gamma']
    curve = base ** power if base >= 1 / 128 else base * (1 / 128) ** (power - 1)
    return [255 * clamp(c + g['gain'] * curve - light) for c in x]


def differences(a, b):
    return [abs(c - d) for first, second in zip(a, b) for c, d in zip(first, second)]


def check_chart(root, receipt):
    source = root / 'neutral.mp4'
    neutral_pixels = rgb(source)
    base = patch_values(neutral_pixels)
    geometry = differences(base, PATCHES)
    checked(max(geometry) <= 12, f'chart fit, orientation or neutral color differs: maximum {max(geometry):.2f}')
    checked(max(color(neutral_pixels, 24, 120, y)[c] for y in (12, 228) for c in range(3)) <= 5,
            '3:2 chart must have black letterbox bars in square output')
    restored = differences(base, patch_values(rgb(root / 'restored.mp4')))
    checked(max(restored) <= 3, f'undo did not restore chart: {max(restored):.2f}')
    out = {'neutral_max_code_error': max(geometry), 'undo_max_code_error': max(restored)}
    for name, settings in receipt['grades'].items():
        observed = patch_values(rgb(root / (name + '.mp4')))
        expected = [grade(value, settings) for value in base]
        error = differences(observed, expected)
        checked(statistics.median(differences(base, observed)) >= 4, name + ' did not change the decoded chart')
        checked(statistics.median(error) <= 8 and max(error) <= 18,
                f'{name}: median {statistics.median(error):.2f}, maximum {max(error):.2f} RGB code error')
        out[name] = {'median_code_error': statistics.median(error), 'maximum_code_error': max(error)}
    return neutral_pixels, out


def check_av(path, codec, baseline=None):
    streams = metadata(path)
    video = next(x for x in streams if x['codec_type'] == 'video')
    audio = next(x for x in streams if x['codec_type'] == 'audio')
    checked((video['codec_name'], video['width'], video['height']) == (codec, 1080, 1080), f'{path.name}: wrong format')
    checked(int(video['nb_read_frames']) == FRAMES and video['avg_frame_rate'] == '30/1' and
            abs(float(video['duration']) - 2) < .001, f'{path.name}: wrong frame count, duration or speed')
    audio_info = audio_format(audio)
    pixels = rgb(path)
    checked(len(pixels) == FRAMES * SIZE * SIZE * 3, 'unexpected decoded size')
    if baseline is not None:
        mean_change = statistics.mean(abs(pixels[i] - baseline[i]) for i in range(0, len(pixels), 251))
        checked(mean_change > 2.0, f'{path.name}: Field-on matches Field-off ({mean_change:.2f})')
    signal = array.array('f')
    signal.frombytes(ff('-i', path, '-map', '0:a:0', '-f', 'f32le', 'pipe:1'))
    channels = [signal[::2], signal[1::2]]
    rate = audio_info['sample_rate_hz']
    audio_start = audio_info['stream_start_seconds']
    pts = json.loads(run('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_frames', '-show_entries',
                         'frame=best_effort_timestamp_time', '-of', 'json', str(path)))['frames']
    times = [float(f['best_effort_timestamp_time']) for f in pts]
    checked(len(times) == FRAMES, 'missing presentation timestamps')
    brightness = [statistics.mean(color(pixels, i, 20, 56)) for i in range(FRAMES)]
    thresholds = [(brightness[i - 2] + brightness[i + 1]) / 2 for i in CUES]
    offsets, leakage = [], []
    for channel, (i, threshold) in enumerate(zip(CUES, thresholds)):
        checked(brightness[i + 1] - brightness[i - 2] > 55, f'{path.name}: cue {i} missing')
        onset = next(j for j in range(i - 3, i + 4) if brightness[j] >= threshold)
        start = max(0, int((times[onset] - audio_start - .16) * rate))
        end = min(len(channels[channel]), int((times[onset] - audio_start + .16) * rate))
        peak = max(abs(x) for x in channels[channel][start:end])
        checked(peak > .05, f'{path.name}: missing cue on channel {channel + 1}')
        other = max(abs(x) for x in channels[1 - channel][start:end])
        leakage.append(round(other / peak, 4))
        checked(other < .15 * peak, f'{path.name}: cue {i} lost its stereo position (opposite/expected {other / peak:.3f})')
        first = next(j for j in range(start, end) if abs(channels[channel][j]) >= .20 * peak)
        audio_time = audio_start + first / rate
        offsets.append(round((audio_time - times[onset]) * 1000, 3))
        checked(onset == i and abs(audio_time - times[onset]) < 1 / 30, f'{path.name}: AV cue {i} offset {offsets[-1]} ms')
    return {'frames': len(times), 'size': [video['width'], video['height']], 'video': codec,
            'audio': audio_info, 'cue_av_offsets_ms': offsets, 'opposite_channel_peak_fraction': leakage}


def check_alpha(root, codec):
    movie = root / 'field-alpha.mov'
    streams = metadata(movie)
    checked(len(streams) == 1 and streams[0]['codec_type'] == 'video', 'Field MOV should be a silent layer')
    stream = streams[0]
    checked(int(stream['nb_read_frames']) == FRAMES and stream['avg_frame_rate'] == '30/1' and
            (stream['width'], stream['height']) == (320, 240) and abs(float(stream['start_time'])) < .001 and
            abs(float(stream['duration']) - 2) < .001,
            'alpha MOV time origin, dimensions or frame count differ from song')
    checked(stream['codec_name'] == ('prores' if codec == 'ProRes 4444' else 'hevc'), 'wrong alpha codec')
    data = ff('-i', movie, '-map', '0:v:0', '-fps_mode', 'passthrough', '-pix_fmt', 'rgba', '-f', 'rawvideo', 'pipe:1')
    size = 320 * 240 * 4
    checked(len(data) == FRAMES * size, 'wrong decoded alpha frame size')
    errors, alpha_errors, movement = [], [], []
    for frame in (2, 12, 24, 36, 58):
        ref = (root / f'opaque-{frame}.bgra').read_bytes(); checked(len(ref) == size, 'missing Metal reference')
        decoded = data[frame * size:(frame + 1) * size]
        alpha = decoded[3::4]
        checked(max(alpha) - min(alpha) >= 16 and min(alpha) < 245, 'decoder returned opaque or constant alpha')
        movement.append(statistics.mean(alpha))
        for i in range(0, size, 4 * 13):
            r, g, b, a = decoded[i:i + 4]; raw_b, raw_g, raw_r = ref[i:i + 3]
            reference_alpha = max(raw_r, raw_g, raw_b)
            alpha_errors.append(abs(a - reference_alpha))
            for under in [(0, 0, 0), (180, 40, 115)]:
                for c, raw, back in zip((r, g, b), (raw_r, raw_g, raw_b), under):
                    errors.append(abs((c * a + back * (255 - a)) / 255 - (raw + back * (255 - reference_alpha) / 255)))
    errors.sort(); alpha_errors.sort()
    ep95, ap95 = errors[int(.95 * len(errors))], alpha_errors[int(.95 * len(alpha_errors))]
    checked(ep95 <= 12 and ap95 <= 8, f'wrong alpha or alpha convention: composite p95 {ep95:.1f}, alpha p95 {ap95:.1f}')
    return {'codec': codec, 'frames': FRAMES, 'alpha_p95_code_error': ap95, 'composite_p95_code_error': ep95,
            'mean_alpha_at_frames_2_12_24_36_58': movement}


def check_sphere(root):
    path = root / 'sphere.mp4'
    checked(not (root / 'invalid-sphere.mp4').exists(), 'rejected 3:2 source left an output file')
    streams = metadata(path)
    video = next(s for s in streams if s['codec_type'] == 'video')
    checked((video['codec_name'], video['width'], video['height'], int(video['nb_read_frames'])) ==
            ('h264', 1920, 960, FRAMES) and video['avg_frame_rate'] == '30/1', 'spherical format differs')
    sphere = next((s for s in video.get('side_data_list', []) if s['side_data_type'] == 'Spherical Mapping'), {})
    checked(sphere.get('projection') == 'equirectangular' and all(sphere.get(k) == 0 for k in ('yaw', 'pitch', 'roll')),
            'missing or unexpected spherical projection or pose')
    views = {}
    for yaw, pitch, expected in [(-90, 0, LEFT), (90, 0, RIGHT), (0, 86, (226, 226, 226)), (0, -86, (22, 24, 25))]:
        view = f'v360=e:flat:yaw={yaw}:pitch={pitch}:h_fov=40:v_fov=35:w=32:h=32'
        pixels = ff('-i', path, '-map', '0:v:0', '-frames:v', 1, '-vf', view, '-pix_fmt', 'rgb24', '-f', 'rawvideo', 'pipe:1')
        center = (16 * 32 + 16) * 3
        observed = list(pixels[center:center + 3])
        checked(len(observed) == 3 and max(abs(a - b) for a, b in zip(observed, expected)) <= 12,
                f'spherical yaw {yaw}, pitch {pitch}: decoded {observed} expected {expected}')
        views[f'yaw {yaw}, pitch {pitch}'] = observed
    return {'size': [video['width'], video['height']], 'frames': FRAMES, 'projection': sphere['projection'],
            'headings_rgb': views}


def check_stem_set(root):
    def stereo(path):
        stream, = metadata(path)
        checked((stream['codec_name'], int(stream['sample_rate']), stream['channels']) ==
                ('pcm_s24le', 48_000, 2), f'{path.name}: expected stereo PCM24 at 48 kHz')
        data = array.array('i')
        data.frombytes(ff('-i', path, '-map', '0:a:0', '-f', 's32le', 'pipe:1'))
        if sys.byteorder != 'little':
            data.byteswap()
        checked(len(data) == 2 * 144_000, f'{path.name}: expected 48,000 input frames and the two-second tail')
        return data

    paths = sorted((root / 'stems').glob('*.wav'))
    checked(len(paths) == len(STEM_TONES), f'expected four distinct stems, found {len(paths)}')
    mix = stereo(root / 'premaster.wav')
    stems = []
    onsets = []
    for i, (path, frequency) in enumerate(zip(paths, STEM_TONES)):
        data = stereo(path)
        onset = next((j // 2 for j in range(0, len(data), 2) if abs(data[j]) > 512), -1)
        checked(abs(onset - (6_000 * i + 1)) <= 1, f'{path.name}: incorrect onset at {onset}')
        for channel, tone in enumerate((frequency, frequency + 64)):
            # Use an exact quarter-second window so a substitute, swapped, or silent stem fails.
            start = onset + 1_000
            samples = data[2 * start + channel:2 * (start + 12_000) + channel:2]
            energy = sum(v*v for v in samples)
            c = sum(v * math.cos(2*math.pi*tone*j/48_000) for j, v in enumerate(samples))
            s = sum(v * math.sin(2*math.pi*tone*j/48_000) for j, v in enumerate(samples))
            checked(energy > 0 and (c*c+s*s)*2/(len(samples)*energy) > 0.98,
                    f'{path.name}: missing {tone} Hz on channel {channel + 1}')
        stems.append(data)
        onsets.append(onset)
    max_error = max(abs(total - sum(parts)) for total, *parts in zip(mix, *stems))
    checked(max_error <= 3*256, f'pre-master and sum differ by {max_error/256} PCM24 steps')
    return {'stems': [p.name for p in paths], 'rate_hz': 48_000, 'frames': len(mix)//2,
            'onset_frames': onsets, 'max_difference_pcm24_steps': max_error/256}


def check_iamf(root):
    path = root / 'Directional.iamf'
    groups = json.loads(run('ffprobe', '-v', 'error', '-show_stream_groups', '-show_streams',
                            '-of', 'json', str(path)))
    streams = groups['streams']
    checked(len(streams) == 4 and all(s['codec_name'] == 'pcm_s24le' and
            int(s['sample_rate']) == 48_000 and s['channels'] == 1 for s in streams),
            'expected four 24-bit 48 kHz mono planes')
    element, presentation = groups['stream_groups']
    layout = element['components'][0]['subcomponents'][0]['channel_layout']
    checked(element['type'] == 'IAMF Audio Element' and layout == 'ambisonic 1' and
            presentation['type'] == 'IAMF Mix Presentation', 'missing first-order scene or mix presentation')
    planes = []
    for i in range(4):
        data = ff('-i', path, '-map', f'0:a:{i}', '-f', 's32le', 'pipe:1')
        plane = array.array('i')
        plane.frombytes(data)
        if sys.byteorder != 'little':
            plane.byteswap()
        checked(len(plane) == 144_137, f'plane {i} lost end trim: decoded {len(plane)} frames')
        planes.append(plane)
    w, y, z, x = planes
    # The track starts hard left, then moves to hard right. In ACN/SN3D these are +Y and -Y.
    checked(max(abs(v) for v in z) == 0, 'horizontal reference gained elevation')
    for begin, end, sign in [(2_000, 20_000, 1), (30_000, 46_000, -1)]:
        checked(max(abs(v) for v in w[begin:end]) > (1 << 26), 'missing directional tone')
        checked(all(abs(y[i] - sign * w[i]) <= 512 and abs(x[i]) <= 512 for i in range(begin, end)),
                'decoded object has the wrong direction')
    checked(max(abs(v) for v in x[23_800:24_200]) > (1 << 26), 'object does not pass through the front')
    checked(all(not any(plane[-137:]) for plane in planes), 'unexpected audio after the two-second tail')
    stereo_path = root / 'aom-stereo.wav'
    # The pinned CLI stores its output filename in 128 bytes. Simulator container paths
    # exceed that limit, so pass basenames from the directory containing the export.
    stereo_path.unlink(missing_ok=True)
    decoder_output = run(os.environ['ECHOEL_IAMF_DECODER'], '-i0', '-o3', stereo_path.name,
                         '-s0', '-d', '24', '-disable_limiter', path.name, cwd=root)
    checked(stereo_path.is_file(), 'AOMedia produced no stereo file: ' +
            decoder_output.decode(errors='replace')[-600:])
    stereo, = metadata(stereo_path)
    checked((stereo['codec_name'], int(stereo['sample_rate']), stereo['channels']) ==
            ('pcm_s24le', 48_000, 2), 'AOMedia did not render the declared stereo presentation')
    pcm = array.array('i')
    pcm.frombytes(ff('-i', stereo_path, '-f', 's32le', 'pipe:1'))
    if sys.byteorder != 'little':
        pcm.byteswap()
    checked(len(pcm) == 2 * len(w), 'AOMedia and FFmpeg disagree on end trim')
    stereo_ratios = []
    for start, end, side in [(2_000, 20_000, 0), (30_000, 46_000, 1)]:
        loud = sum(v*v for v in pcm[2*start+side:2*end:2])
        quiet = sum(v*v for v in pcm[2*start+1-side:2*end:2])
        checked(loud > 100 * quiet and loud > 0, 'AOMedia stereo follows the wrong hemisphere')
        stereo_ratios.append(round(loud/max(quiet, 1), 2))
    return {'rate_hz': 48_000, 'decoded_frames_per_axis': len(w), 'channels': layout,
            'frames_in_final_packet': len(w) % 960, 'object_motion': ['left', 'front', 'right'],
            'aom_stereo_frames': len(pcm)//2, 'aom_correct_to_opposite_energy_ratio': stereo_ratios,
            'file_sha256': hashlib.sha256(path.read_bytes()).hexdigest()}



def prepare_impulses(root):
    import struct
    import wave
    for name, length, left, right in [
            ('pluck', 256, (80, 16384), (80, 16384)),
            ('cab-a', 32, (0, 16384), (5, -8192)),
            ('cab-b', 32, (16, -8192), (26, 4096))]:
        with wave.open(str(root / (name + '.wav')), 'wb') as out:
            out.setparams((2, 2, 48_000, length, 'NONE', 'not compressed'))
            out.writeframes(b''.join(struct.pack('<hh', left[1] if i == left[0] else 0,
                                                 right[1] if i == right[0] else 0) for i in range(length)))


def check_selected_midi(root):
    from io import BytesIO
    raw = (root / 'selected.mid').read_bytes()
    checked(raw[:18] == bytes.fromhex('4d546864 00000006 0000 0001 03c0 4d54726b') and
            int.from_bytes(raw[18:22], 'big') == len(raw) - 22, 'expected one format-0 MIDI track at 960 PPQ')
    track = BytesIO(raw[22:])

    def byte():
        data = track.read(1)
        checked(len(data) == 1, 'truncated MIDI event')
        return data[0]

    def variable():
        value = 0
        for _ in range(4):
            b = byte()
            value = (value << 7) + (b & 127)
            if b < 128:
                return value
        raise ValueError('invalid MIDI variable-length number')

    tick, status = 0, None
    meta, channel = [], []
    while track.tell() < len(raw) - 22:
        tick += variable()
        first = byte()
        if first == 255:
            kind, length = byte(), variable()
            payload = track.read(length)
            checked(len(payload) == length, 'truncated MIDI meta event')
            meta.append((tick, kind, payload))
            status = None
        else:
            if first >= 128:
                status, first = first, byte()
            checked(status in (0x80, 0x90, 0xb0) and first < 128, 'unexpected MIDI status, channel or data')
            second = byte()
            checked(second < 128, 'invalid MIDI data')
            channel.append((tick, status, first, second))
    checked(sorted(meta) == sorted([(0, 3, b'Lead A4'), (0, 0x51, bytes.fromhex('07a120')),
                                    (0, 0x58, bytes((4, 2, 24, 8))), (3840, 0x2f, b'')]),
            f'clip metadata, tempo, meter or trailing silence changed: {meta}')
    checked(channel == [(0, 0x90, 69, 93), (2400, 0x80, 69, 64), (2880, 0x90, 81, 78),
                        (3360, 0x80, 81, 64), (3600, 0xb0, 11, 102)], f'wrong clip MIDI events: {channel}')
    return {'format': 0, 'ppq': 960, 'ticks': tick, 'events_tick_status_data': channel,
            'sha256': hashlib.sha256(raw).hexdigest()}


def music_stereo(path):
    stream, = metadata(path)
    checked((stream['codec_name'], int(stream['sample_rate']), stream['channels']) == ('pcm_s24le', 48_000, 2),
            path.name + ': expected 24-bit, 48 kHz stereo WAV')
    data = array.array('i')
    data.frombytes(ff('-i', path, '-map', '0:a:0', '-f', 's32le', 'pipe:1'))
    if sys.byteorder != 'little':
        data.byteswap()
    return [data[::2], data[1::2]]


def check_tuned_mix(root):
    signal = music_stereo(root / 'tuned.wav')
    found = {}
    for target, start, end in [(437.25, 0.75, 1.5), (874.50, 2.08, 2.22), (218.625, 2.75, 3.40)]:
        hertz = []
        for channel in signal:
            part = channel[round(start * 48_000):round(end * 48_000)]
            checked(len(part) > 0 and max(part) > 2**20, f'missing {target} Hz test note')
            crossings = [i - a/(b-a) for i, (a,b) in enumerate(zip(part, part[1:])) if a <= 0 < b]
            checked(len(crossings) > 80, f'too few rising crossings for {target} Hz')
            average = statistics.mean(crossings)
            centre = (len(crossings) - 1) / 2
            # Slope in frames per period across all interpolated rising crossings.
            period = sum((i-centre)*(pos-average) for i, pos in enumerate(crossings)) / sum(
                (i-centre)**2 for i in range(len(crossings)))
            measured = 48_000 / period
            checked(abs(measured-target) < .025, f'expected {target} Hz, measured {measured:.5f} Hz')
            hertz.append(round(measured, 6))
        found[str(target)] = hertz
    return {'stereo_hz': found, 'sample_rate_hz': 48_000, 'frames': len(signal[0])}


def check_replaced_impulse(root):
    measurements = {}
    for name, taps in [('first', (80, 85)), ('second', (96, 106)),
                       ('undo', (80, 85)), ('reopened', (96, 106))]:
        channels = music_stereo(root / ('ir-' + name + '.wav'))
        peaks = []
        for data, index in zip(channels, taps):
            checked(len(data) > index and abs(data[index]) > 2**20, f'{name}: missing cabinet tap at {index}')
            other = max(max(map(abs, data[:index]), default=0), max(map(abs, data[index+1:]), default=0))
            checked(other <= 3*256, f'{name}: unexpected extra cabinet audio {other / 256:.1f} PCM24 steps')
            peaks.append(data[index])
        measurements[name] = {'frames': taps, 'signed_pcm24_peaks': [v//256 for v in peaks]}
    first, second, undo, reopened = [m['signed_pcm24_peaks'] for m in measurements.values()]
    checked(first[0] > 0 and abs(first[0] + 2*first[1]) <= 3, 'first stereo cabinet gain or polarity changed')
    checked(all(abs(a + 2*b) <= 3 for a, b in zip(first, second)), 'replacement cabinet has wrong gain or polarity')
    checked(first == undo and second == reopened, 'undo or reopen changed the cabinet render')
    return measurements


def check_film_director(root):
    movie = root / 'film-director.mp4'
    streams = metadata(movie)
    picture = next(s for s in streams if s['codec_type'] == 'video')
    sound = next(s for s in streams if s['codec_type'] == 'audio')
    checked((int(picture['width']), int(picture['height'])) == (1920, 1080), 'expected landscape Studio film')
    checked(picture['codec_name'] == 'h264' and abs(float(picture['duration']) - 2) <= 1 / 24,
            'expected two seconds of native H.264 picture')
    colors = []
    for timestamp in (0.5, 1.5):
        pixel = ff('-ss', str(timestamp), '-i', movie, '-frames:v', '1', '-vf', 'scale=1:1:flags=area',
                   '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-')
        checked(len(pixel) == 3, 'missing film sample')
        colors.append(list(pixel))
    checked(colors[0][0] > colors[0][2] + 12 and colors[1][2] > colors[1][0] + 12, 'shot order or colors changed')
    def peak(path):
        samples = array.array('f', ff('-i', path, '-map', '0:a:0', '-ac', '1', '-f', 'f32le', '-'))
        return max(map(abs, samples), default=0)
    mix_peak, location_peak = peak(movie), peak(root / 'film-location.m4a')
    checked(mix_peak > 0.001 and location_peak > 0.001, 'missing MIDI score or source sound')
    caps = json.loads((root / 'film-capabilities.json').read_text())
    if caps['speech'].startswith('rendered'):
        checked(peak(root / 'film-voice.wav') > 0.0001, 'narration file contains no audible signal')
    return {'colors': colors, 'video_seconds': picture['duration'], 'audio_codec': sound['codec_name'],
            'mix_peak': mix_peak, 'source_audio_peak': location_peak, 'device_capabilities': caps}


def verify(root):
    receipt = json.loads((root / 'done.json').read_text())
    failures = dict(receipt.get('errors', {}))
    if receipt.get('error'):
        failures['producer'] = receipt['error']
    result = {}
    if receipt.get('midi2Original'):
        result['MU06_original'] = receipt['midi2Original']
    else:
        failures.setdefault('MU06-original', 'MIDI 2.0 original capture and native playback did not complete.')
    if receipt.get('streamStopVerified'):
        result['AV10_stop'] = 'Interrupted retry cancelled, retired publisher refused reuse, late drops isolated, replacement closed.'
    else:
        failures.setdefault('AV10-stop', 'Publisher lifetime check did not complete.')

    def measure(name, check):
        try:
            result[name] = check()
        except (ValueError, FileNotFoundError, subprocess.CalledProcessError, KeyError, StopIteration, IndexError) as error:
            failures[name] = str(error) or 'missing expected stream or frame'

    measure('FilmDirector', lambda: check_film_director(root))

    def color_variants():
        checked(set(receipt['grades']) == {'exposure', 'auto', 'matched'}, 'missing graded output')
        return check_chart(root, receipt)[1]

    def observed(path):
        keys = ('codec_type', 'codec_name', 'channels', 'sample_rate', 'start_time', 'duration',
                'width', 'height', 'avg_frame_rate', 'nb_read_frames', 'side_data_list')
        return [{k: s[k] for k in keys if k in s} for s in metadata(path)]

    for name in ('neutral.mp4', 'field-h264.mp4', 'field-hevc.mp4', 'sphere.mp4', 'field-alpha.mov'):
        path = root / name
        if path.is_file():
            measure(name + '_streams', lambda: observed(path))
            print(name, json.dumps(result.get(name + '_streams')), flush=True)
    measure('ST14_iOS_document_share', lambda: check_iamf(root))
    measure('MU01_selected_clip_MIDI', lambda: check_selected_midi(root))
    measure('MU07_MU10_MU12_reopened_concert_pitch', lambda: check_tuned_mix(root))
    measure('MU24_iOS_replace_IR', lambda: check_replaced_impulse(root))
    measure('MU10_iOS_stems', lambda: check_stem_set(root))
    measure('AV03', color_variants)
    measure('neutral_H264', lambda: check_av(root / 'neutral.mp4', 'h264'))
    measure('Q19', lambda: check_sphere(root))
    measure('Q19_audio', lambda: audio_format(next(s for s in metadata(root / 'sphere.mp4') if s['codec_type'] == 'audio')))
    if receipt['metal']:
        for kind in ('h264', 'hevc'):
            measure('AV04_' + kind, lambda: check_av(root / f'field-{kind}.mp4', kind, rgb(root / 'neutral.mp4')))
    else:
        result['AV04'] = 'UNAVAILABLE: this Simulator exposes no Metal device'
    if receipt.get('alphaCodec'):
        measure('AV05', lambda: check_alpha(root, receipt['alphaCodec']))
    else:
        result['AV05'] = 'UNAVAILABLE: no Metal device or supported Apple alpha output'
    for row, value in result.items():
        if isinstance(value, str) and value.startswith('UNAVAILABLE'):
            print('::warning::' + row + ' ' + value, flush=True)
    report = json.dumps({'measurements': result, 'errors': failures}, indent=2)
    print(report, flush=True)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
            summary.write('### Studio media readback\n\n```json\n' + report + '\n```\n')
    checked(not failures, 'one or more Apple media cases failed')
    return result


if __name__ == '__main__':
    operation, directory = sys.argv[1:]
    {'prepare': prepare, 'verify': verify}[operation](Path(directory))
