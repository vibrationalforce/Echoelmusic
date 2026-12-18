"""Tests for render_hazards.py, on fixtures only (Law 8: no test reads source)."""

import contextlib
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import render_hazards as census  # noqa: E402


def classes(source, path="fixture.swift"):
    hits, _ = census.census(path, source)
    return [(h["line"], h["class"]) for h in hits]


def blocks_as_expected():
    return [{"file": "f.swift", "line": n + 1, "kind": kind, "read": True}
            for kind, count in census.LAW5_BLOCKS.items() for n in range(count)]


class RenderHazardCensusTests(unittest.TestCase):
    def test_the_selftest_passes(self):
        with contextlib.redirect_stdout(io.StringIO()):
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

    def test_a_node_without_a_closure_does_not_read_the_next_body(self):
        source = "let n = AVAudioSinkNode(receiverBlock: block)\n\nfunc idle() {\n    names.append(1)\n}\n"
        self.assertEqual(classes(source), [])
        _, _, blocks = census.survey("f.swift", source)
        self.assertEqual([(b["line"], b["kind"], b["read"]) for b in blocks], [(1, "AVAudioSinkNode", False)])

    def test_a_lock_a_queue_a_print_and_a_file_each_have_their_class(self):
        source = ("func process() {\n    m.lock()\n    DispatchQueue.main.async { }\n    print(1)\n"
                  "    let d = Data(contentsOf: u)\n}\n")
        self.assertEqual(classes(source), [(2, "lock"), (3, "gcd_or_task"), (4, "log_or_print"), (5, "allocation"),
                                           (5, "file_io")])

    def test_every_expected_block_read_is_no_problem(self):
        self.assertEqual(census.block_problems(blocks_as_expected()), [])

    def test_an_unread_block_is_named_with_its_place(self):
        blocks = blocks_as_expected()
        blocks[0] = dict(blocks[0], file="App/Engine/AudioEngine.swift", line=2274, read=False)
        problems = census.block_problems(blocks)
        self.assertEqual(len(problems), 1)
        self.assertTrue(problems[0].startswith("App/Engine/AudioEngine.swift:2274: "), problems[0])

    def test_a_missing_or_extra_block_is_named_by_its_kind(self):
        blocks = [b for b in blocks_as_expected() if b["kind"] != "AVAudioSinkNode"]
        blocks.append({"file": "g.swift", "line": 9, "kind": "internalRenderBlock", "read": True})
        problems = census.block_problems(blocks)
        self.assertEqual(sorted(p.split(":")[0] for p in problems), ["AVAudioSinkNode", "internalRenderBlock"])

    def test_the_tree_census_exits_2_when_a_law5_block_is_not_read(self):
        blocks = blocks_as_expected()
        blocks[-1] = dict(blocks[-1], read=False)
        real = census.tree_census
        census.tree_census = lambda: ([], 7, 3, blocks)
        try:
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(census.main([]), 2)
            self.assertIn("internalRenderBlock is created here", err.getvalue())
            census.tree_census = lambda: ([], 7, 3, blocks_as_expected())
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(census.main([]), 0)
        finally:
            census.tree_census = real

    def test_the_limit_is_read_in_both_spellings(self):
        self.assertEqual(census.parse_args(["--max=5"])["max"], 5)
        self.assertEqual(census.parse_args(["--max", "7", "--json"]), {"json": True, "max": 7, "selftest": False})
        hit = {"file": "f.swift", "line": 1, "function": "render", "class": "allocation", "offline": False, "text": "x"}
        real = census.tree_census
        census.tree_census = lambda: ([hit, dict(hit, line=2)], 7, 3, blocks_as_expected())
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(census.main(["--max=1"]), 1)
                self.assertEqual(census.main(["--max=2"]), 0)
        finally:
            census.tree_census = real

    def test_an_argument_it_does_not_know_exits_2(self):
        for argv in (["--bogus"], ["--max"], ["--max=x"], ["--max", "-1"], ["--max=²"], ["json"]):
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(census.main(argv), 2, argv)
            self.assertIn("usage:", err.getvalue())

    def test_a_census_that_reads_nothing_is_a_finding(self):
        here = os.getcwd()
        empty = os.path.dirname(os.path.abspath(__file__))
        try:
            os.chdir(empty)  # no EchoelStudio/ below this folder: the census finds no file
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(census.main([]), 2)
        finally:
            os.chdir(here)


if __name__ == "__main__":
    unittest.main()
