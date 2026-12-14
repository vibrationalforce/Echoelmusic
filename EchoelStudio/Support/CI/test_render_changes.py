import unittest
from pathlib import Path
from check_render_changes import additions, fingerprint


class RenderChanges(unittest.TestCase):
    def test_output_scan_is_inside_the_source_node_measurement(self):
        # The app target cannot be imported by the portable package tests.
        path = Path(__file__).resolve().parents[2] / "App/Engine/AudioEngine.swift"
        source = path.read_text(encoding="utf-8")
        callback = source.split("return AVAudioSourceNode(format: format)", 1)[1].split("\n    }", 1)[0]
        self.assertEqual(callback.count("mach_absolute_time()"), 2)
        self.assertEqual(callback.count("core.load.recordOutput("), 1)
        self.assertEqual(callback.count("core.load.record("), 1)
        self.assertIn("core.render(", callback)
        self.assertLess(callback.index("mach_absolute_time()"), callback.index("core.render("))
        self.assertLess(callback.rindex("core.render("), callback.index("core.load.recordOutput("))
        self.assertLess(callback.index("core.load.recordOutput("), callback.rindex("mach_absolute_time()"))

    def test_move_replace_and_duplicate(self):
        item = dict(file="Kernel.swift", function="render", text="list.append(x)", line=5, **{"class": "allocation"})
        baseline = [fingerprint(item)]
        self.assertFalse(additions([dict(item, line=7)], baseline))
        self.assertTrue(additions([dict(item, text="list.append(y)")], baseline))
        self.assertTrue(additions([item, item], baseline))
        self.assertTrue(additions([dict(item, **{"class": "lock"})], baseline))


if __name__ == "__main__":
    unittest.main()
