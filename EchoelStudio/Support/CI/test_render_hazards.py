"""Tests for render_hazards.py, on fixtures only (Law 8: no test reads source)."""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import render_hazards as census  # noqa: E402


def classes(source, path="fixture.swift"):
    hits, _ = census.census(path, source)
    return [(h["line"], h["class"]) for h in hits]


class RenderHazardCensusTests(unittest.TestCase):
    def test_the_selftest_passes(self):
        self.assertTrue(census.selftest())

    def test_a_hit_names_its_line_and_function(self):
        hits, count = census.census("a.swift", "struct K {\n    func render(n: Int) {\n        log.append(n)\n    }\n}\n")
        self.assertEqual(count, 1)
        self.assertEqual([(h["line"], h["function"], h["class"]) for h in hits], [(3, "render", "allocation")])

    def test_one_line_counts_once_per_class(self):
        self.assertEqual(classes("func render() {\n    a.append(1); b.append(2)\n}\n"), [(2, "allocation")])

    def test_offline_is_a_tag_from_the_file_name_never_a_drop(self):
        hits, _ = census.census("Engine/OfflineRender.swift", "func render() {\n    x.append(1)\n}\n")
        self.assertEqual([h["offline"] for h in hits], [True])
        hits, _ = census.census("Engine/EngineCore.swift", "func render() {\n    x.append(1)\n}\n")
        self.assertEqual([h["offline"] for h in hits], [False])

    def test_the_source_node_block_counts_and_its_factory_signature_does_not(self):
        source = ("func make() -> AVAudioSourceNode {\n    names.append(1)\n"
                  "    return AVAudioSourceNode(format: f) { _, _, n, l in\n        q.append(2)\n        return 0\n    }\n}\n")
        self.assertEqual(classes(source), [(4, "allocation")])

    def test_a_lock_a_queue_a_print_and_a_file_each_have_their_class(self):
        source = ("func process() {\n    m.lock()\n    DispatchQueue.main.async { }\n    print(1)\n"
                  "    let d = Data(contentsOf: u)\n}\n")
        self.assertEqual(classes(source), [(2, "lock"), (3, "gcd_or_task"), (4, "log_or_print"), (5, "allocation"),
                                           (5, "file_io")])

    def test_a_census_that_reads_nothing_is_a_finding(self):
        here = os.getcwd()
        empty = os.path.dirname(os.path.abspath(__file__))
        try:
            os.chdir(empty)  # no EchoelStudio/ below this folder: the census finds no file
            self.assertEqual(census.main([]), 2)
        finally:
            os.chdir(here)


if __name__ == "__main__":
    unittest.main()
