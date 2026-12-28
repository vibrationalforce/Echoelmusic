import math
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import wave

from pack_ambix import pack


def make_wave(path, channels=4, rate=48_000, width=2, frames=1_057):
    with wave.open(str(path), "wb") as output:
        output.setparams((channels, width, rate, 0, "NONE", ""))
        samples = bytearray()
        for frame in range(frames):
            for component in range(channels):
                level = (1 << (8 * width - 3)) - 1
                value = round(level * math.sin((component + 1) * frame * 0.13))
                samples.extend(value.to_bytes(width, "little", signed=True))
        output.writeframes(samples)


class PackAmbixTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.source = Path(work.name) / "source.wav"
        self.out = Path(work.name) / "scene.iamf"

    def test_preserves_each_16_and_24_bit_component_and_final_partial_frame(self):
        for width, frames, suffix in [(2, 1_920, ".iamf"), (3, 1_057, ".iamf"), (3, 1_057, ".mp4")]:
            with self.subTest(width=width, suffix=suffix):
                self.out = self.out.with_suffix(suffix)
                make_wave(self.source, width=width, frames=frames)
                pack(self.source, self.out)
                with wave.open(str(self.source), "rb") as original:
                    interleaved = original.readframes(frames)
                fmt = {2: "s16le", 3: "s24le"}[width]
                for n in range(4):
                    decoded = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(self.out),
                                                       "-map", f"0:a:{n}", "-f", fmt, "-"])
                    expected = b"".join(interleaved[i:i + width]
                                        for i in range(n * width, len(interleaved), 4 * width))
                    self.assertEqual(decoded, expected)
                self.out.unlink()

    @unittest.skipUnless(shutil.which("iamfdec"), "AOMedia reference renderer unavailable")
    def test_reference_stereo_has_the_authored_left_and_right_directions(self):
        self.out = self.out.with_suffix(".mp4")
        frames_per_side = 9_600
        with wave.open(str(self.source), "wb") as output:
            output.setparams((4, 2, 48_000, 0, "NONE", ""))
            data = bytearray()
            for side in (1, -1):  # ACN 1 (Y) is positive to the left.
                for frame in range(frames_per_side):
                    sample = round(3_000 * math.sin(2 * math.pi * 500 * frame / 48_000))
                    data.extend(struct.pack("<hhhh", sample, side * sample, 0, 0))
            output.writeframes(data)
        pack(self.source, self.out)
        rendered = self.out.with_suffix(".wav")
        subprocess.run(["iamfdec", "-i1", "-o3", str(rendered), "-s0", "-d", "16",
                        "-disable_limiter", str(self.out)], check=True, capture_output=True)
        pcm = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(rendered), "-f", "s16le", "-"])
        stereo = list(struct.iter_unpack("<hh", pcm))
        self.assertEqual(len(stereo), frames_per_side * 2)
        for index in range(2):
            region = stereo[index * frames_per_side + 960:(index + 1) * frames_per_side - 960]
            power = [sum(frame[channel] ** 2 for frame in region) for channel in range(2)]
            self.assertGreater(power[index], 2 * power[1 - index])

    def test_rejects_unsupported_channels_rate_and_width_before_publication(self):
        for channels, rate, width in [(2, 48_000, 2), (4, 44_100, 3), (4, 48_000, 4)]:
            with self.subTest(profile=(channels, rate, width)):
                make_wave(self.source, channels=channels, rate=rate, width=width)
                with self.assertRaises(ValueError):
                    pack(self.source, self.out)
                self.assertFalse(self.out.exists())

    def test_failed_audio_verification_leaves_no_export_or_work_file(self):
        make_wave(self.source)
        with patch("pack_ambix.fingerprints", side_effect=[["source"], ["different"]]):
            with self.assertRaisesRegex(ValueError, "Decoded PCM differs"):
                pack(self.source, self.out)
        self.assertEqual(list(self.source.parent.iterdir()), [self.source])

    def test_preserves_existing_output(self):
        make_wave(self.source)
        self.out.write_bytes(b"original")
        with self.assertRaises(ValueError):
            pack(self.source, self.out)
        self.assertEqual(self.out.read_bytes(), b"original")


if __name__ == "__main__":
    unittest.main()
