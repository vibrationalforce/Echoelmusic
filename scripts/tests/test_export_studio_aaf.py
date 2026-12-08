"""Behaviour tests for the optional Studio stem AAF desktop CLI (pyaaf2 1.7.1)."""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import wave

import aaf2


CLI = Path(__file__).resolve().parents[1] / "export-studio-aaf.py"


def wave_bytes(path, frames, scale):
    audio = b"".join(value.to_bytes(3, "little", signed=True)
                     for n in range(frames) for value in (n*scale+1, -n*scale-2))
    with wave.open(str(path), "wb") as w:
        w.setparams((2, 3, 48000, frames, "NONE", "not compressed"))
        w.writeframes(audio)
    # A minimal independent RIFF cue at sample 5, with UTF-8 label "Hit".
    cue = struct.pack("<4sIIII4sIII", b"cue ", 28, 1, 1, 5, b"data", 0, 0, 5)
    label = struct.pack("<4sI4s4sII4s", b"LIST", 20, b"adtl", b"labl", 8, 1, b"Hit\0")
    with path.open("r+b") as f:
        f.seek(0, 2)
        f.write(cue + label)
        end = f.tell()
        f.seek(4)
        f.write(struct.pack("<I", end-8))
    return audio


class StudioAAFTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.stems = self.root / "Stems"
        self.stems.mkdir()
        self.aaf = self.root / "session.aaf"

    def cli(self, *args, success=True):
        proc = subprocess.run([sys.executable, str(CLI), *map(str, args)], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0 if success else 1, proc.stderr)
        return proc

    def test_two_stems_and_cues_roundtrip_off_picture_frame(self):
        inputs = [self.stems/"01 Keys.wav", self.stems/"02 Bass.wav"]
        originals = [wave_bytes(path, 17, scale) for path, scale in zip(inputs, (23, 31))]
        self.cli("pack", self.stems, self.aaf, "--start-frame", "108000")

        with aaf2.open(str(self.aaf)) as file:
            top, = file.content.toplevel()
            self.assertEqual(len(list(file.content.essencedata)), 4)
            sound = [s for s in top.slots if s.media_kind == "Sound"]
            self.assertEqual([s.name for s in sound], ["Keys L", "Keys R", "Bass L", "Bass R"])
            for s in sound:
                self.assertEqual([(clip.start, clip.length) for clip in s.segment.components], [(0, 5), (5, 12)])
            markers, = [s for s in top.slots if s.media_kind == "DescriptiveMetadata"]
            cue, = markers.segment.components
            self.assertEqual((cue["Position"].value, cue["Comment"].value), (5, "Hit"))
            self.assertEqual(set(cue["DescribedSlots"].value), {s.slot_id for s in sound})
            tc, = [s for s in top.slots if s.media_kind == "Timecode"]
            self.assertEqual((tc.segment.start, tc.segment.length), (108000, 1))

        # Open a transfer directory containing only the AAF after deleting the originals.
        sent = self.root/"Transfer"
        sent.mkdir()
        self.aaf = self.aaf.rename(sent/self.aaf.name)
        expected = {p.name: p.read_bytes() for p in inputs}
        for p in inputs:
            p.unlink()
        restored = self.root/"Restored"
        self.cli("unpack", self.aaf, restored)
        self.assertEqual({p.name: p.read_bytes() for p in restored.iterdir()}, expected)

        if native_tool := os.environ.get("LIBAAF_TOOL"):
            output = self.root/"Native PCM"
            output.mkdir()
            subprocess.run([native_tool, "--no-color", "--extract-essences", "--extract-format", "wav",
                            "--extract-path", str(output), str(self.aaf)], cwd=sent, check=True, capture_output=True)
            for index, pcm in enumerate(originals, 1):
                for channel, side in enumerate(("L", "R")):
                    with wave.open(str(output/f"Stem-{index:04d}-{side}.wav"), "rb") as w:
                        self.assertEqual((w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()),
                                         (1, 3, 48000, 17))
                        self.assertEqual(w.readframes(17), b"".join(pair[channel] for pair in struct.iter_unpack("<3s3s", pcm)))

    def test_inconsistent_stems_and_existing_output(self):
        wave_bytes(self.stems/"01 Keys.wav", 17, 23)
        wave_bytes(self.stems/"02 Bass.wav", 18, 31)
        self.cli("pack", self.stems, self.aaf, success=False)
        self.assertFalse(self.aaf.exists())
        self.aaf.write_bytes(b"earlier export")
        self.cli("pack", self.stems, self.aaf, success=False)
        self.assertEqual(self.aaf.read_bytes(), b"earlier export")


if __name__ == "__main__":
    unittest.main()
