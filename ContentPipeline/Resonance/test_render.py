"""Offline regression checks. Requires Python 3, FFmpeg and ffprobe."""
import base64
import itertools
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import wave

import render


class ExportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.pcm = bytes(render.SAMPLES * 2)

    def wave(self, pcm, channels=1, rate=48000, size=2):
        path = self.work / "input recording.wav"
        with wave.open(str(path), "wb") as file:
            file.setparams((channels, size, rate, 0, "NONE", "NONE"))
            file.writeframes(pcm)
        return path

    def test_srt_grid(self):
        cues = [{"start": 0, "end": 0.5001, "text": "Hören"},
                {"start": 0.5, "end": 12.8, "text": "Zwei\nZeilen"}]
        self.assertEqual(render.captions(cues),
            "1\n00:00:00,000 --> 00:00:00,500\nHören\n\n"
            "2\n00:00:00,500 --> 00:00:12,800\nZwei Zeilen\n\n")
        for changed in ({"start": -1}, {"end": 0}, {"end": 0.51}, {"end": float("nan")},
                        {"text": " "}, {"text": "-->"}):
            with self.assertRaises(ValueError):
                render.captions([cues[0] | changed, cues[1]])

    def test_reject_invalid_wav(self):
        for size, count in [(1, 100), (2, 0), (2, render.SAMPLES + 1)]:
            with self.assertRaises(ValueError):
                render.read_wav(self.wave(bytes(size * count), size=size))
        with self.assertRaises(ValueError):
            render.lesson_input(self.wave(self.pcm[:-2]))
        with self.assertRaises(ValueError):
            render.lesson_input(self.wave(self.pcm, rate=96000))
        path = self.wave(self.pcm)
        path.write_bytes(path.read_bytes()[:-2])
        with self.assertRaises(ValueError):
            render.lesson_input(path)

    def test_stereo_safe_average(self):
        stereo = struct.pack("<hhhh", 32767, 32767, -32768, 32766) * (render.SAMPLES // 2)
        source = render.lesson_input(self.wave(stereo, channels=2))
        self.assertEqual(base64.b64decode(source),
                         struct.pack("<hh", 32767, -1) * (render.SAMPLES // 2))

    def test_never_overwrite(self):
        output = self.work / "take.mp4"
        for name in (output, output.with_suffix(".srt")):
            name.write_bytes(b"keep")
            with self.assertRaises(FileExistsError):
                render.render(output, srt=True, node=True)
            self.assertEqual(name.read_bytes(), b"keep")
            name.unlink()

    def test_bad_frame_and_pcm(self):
        with self.assertRaises(ValueError):
            next(render.images(["data:text/html;base64,QQ=="]))
        with self.assertRaises(ValueError):
            render.encode(self.work, 540, self.pcm[:-2], [])

    @staticmethod
    def frames(count):
        data = subprocess.check_output(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
            "color=c=red:s=540x960", "-frames:v", "1", "-f", "image2pipe", "-c:v", "mjpeg", "pipe:1"])
        return itertools.repeat(data, count)

    def test_reject_missing_frame(self):
        with self.assertRaisesRegex(ValueError, "duration"):
            render.encode(self.work, 540, self.pcm, self.frames(render.FRAMES - 1))

    def test_mix_short_voice_and_verify_timing(self):
        voice = self.wave(struct.pack("<hh", 10000, 8000) * 1000, channels=2, rate=16000)
        movie = render.encode(self.work, 540, self.pcm, self.frames(render.FRAMES), voice)
        data = movie.read_bytes()
        self.assertLess(data.index(b"moov"), data.index(b"mdat"))
        decoded = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(movie),
                                           "-map", "0:a", "-f", "s16le", "pipe:1"])
        self.assertEqual(len(decoded), 614400 * 2)
        self.assertGreater(struct.unpack_from("<h", decoded, 1000)[0], 2000)
        self.assertEqual(decoded[-48000:], bytes(48000))


if __name__ == "__main__":
    unittest.main()
