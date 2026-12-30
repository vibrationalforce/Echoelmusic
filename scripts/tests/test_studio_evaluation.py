"""The fixed EchoelAI comparison: which inference times count, and what a comparison is bound to.

Synthetic traces stand in for the two compiled evaluators, so no number in here is a measurement.
No Swift, no model, no network. Run from the repository root with:
python3 scripts/tests/test_studio_evaluation.py -v
Use --source PATH for the compare.py of an alternate checkout.
"""
import argparse
import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import shutil
import tarfile
import tempfile
import unittest
from unittest import mock

SOURCE = Path(__file__).resolve().parents[2] / "EchoelStudio/Core/Evaluation/compare.py"
ROLES = ("reference", "candidate")
COMMITS = {"old^{commit}": "1" * 40, "new^{commit}": "2" * 40}
TIME = "inferenceMilliseconds"


def refuse(constant):
    raise AssertionError("not JSON: " + constant)


class Programs:
    """Answers for git, swift and the two compiled evaluators, and keeps what each of them was given."""

    def __init__(self, runs, swift=("Swift 6", "Swift 6"), meanwhile=None):
        self.runs, self.swift, self.meanwhile = runs, list(swift), meanwhile
        self.sources, self.cases, self.order = [], [], []

    def check_output(self, args, cwd=None, text=False, **_):
        args = [str(a) for a in args]
        if args[:2] == ["git", "archive"]:
            archive = io.BytesIO()
            tarfile.open(fileobj=archive, mode="w").close()
            return archive.getvalue()
        if args[0] == "git":
            return COMMITS.get(args[-1], "/")
        if args == ["swift", "--version"]:
            return self.swift.pop(0) if len(self.swift) > 1 else self.swift[0]
        if args[0] == "swift":
            return args[args.index("--package-path") + 1]
        if args[0] in ("sysctl", "sw_vers"):
            return "synthetic"
        role = next(r for r in ROLES if r in Path(args[0]).parts)
        self.cases.append(Path(args[2]).read_text())
        self.order.append(role)
        return json.dumps(self.runs[role].pop(0))

    def run(self, args, **_):
        suite = Path(args[args.index("--package-path") + 1])
        self.sources.append((suite / "Sources/FrozenEvaluation/Evaluate.swift").read_text())
        if self.meanwhile:
            self.meanwhile()


class FrozenComparisonTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.suite = self.folder / "suite"
        shutil.copytree(SOURCE.resolve().parent, self.suite)
        spec = importlib.util.spec_from_file_location("compare_under_test", self.suite / SOURCE.name)
        self.tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.tool)
        self.identifiers = [case["id"] for case in json.loads((self.suite / "cases-v1.json").read_text())]
        self.count = 0

    def rounds(self, count=3, timed=True):
        """Every case passes and every time differs, as it does on a real clock."""
        runs = {role: [] for role in ROLES}
        for offset, role in enumerate(ROLES):
            for index in range(count):
                trials = [dict(id=i, status="passed", detail="", prompt="synthetic " + i) for i in self.identifiers]
                if timed:
                    for place, trial in enumerate(trials):
                        trial[TIME] = 500 + 10 * index + place + offset / 8
                runs[role].append(dict(mode="model", availability="available", manualFallbackWorks=True, trials=trials))
        return runs

    def compare(self, runs, mode="model", model="asset 1", pin="right", cases=None, **programs):
        self.count += 1
        output = self.folder / f"result-{self.count}"
        args = argparse.Namespace(reference="old", candidate="new", mode=mode, rounds=len(runs["reference"]), jobs=1,
                                  output=output, cases=cases, model_version=model, suite_sha256=None)
        fake = Programs(copy.deepcopy(runs), **programs)
        # Only the comparison's own calls: Python asks the system things through subprocess too.
        with mock.patch.object(self.tool, "subprocess", fake), contextlib.redirect_stdout(io.StringIO()):
            if pin == "right":
                # The independent reviewer's pin: read off a replay of the same evaluator and cases.
                probe = argparse.Namespace(**{**vars(args), "mode": "replay", "rounds": 1, "output": output / "pin"})
                with mock.patch.object(self.tool, "subprocess", Programs(self.rounds(1, timed=False))):
                    self.tool.compare(probe)
                pin = json.loads((output / "pin/comparison.json").read_text())["evaluatorSHA256"]
                shutil.rmtree(output)
            args.suite_sha256 = pin
            code = self.tool.compare(args)
        # Whatever the evaluators printed, the verdict itself stays plain JSON.
        report = json.loads((output / "comparison.json").read_text(), parse_constant=refuse)
        self.assertEqual(code, 0 if report["passed"] else 2)
        self.assertEqual(report["passed"], not report["reasons"])
        self.programs = fake
        return report

    def p95(self, report):
        return [report["scores"][role]["latencyP95Milliseconds"] for role in ROLES]

    def assertUnmeasured(self, report, role):
        self.assertFalse(report["passed"])
        self.assertIsNone(report["scores"][role]["latencyP95Milliseconds"], "a partial sample has no p95")

    def test_all_24_times_of_both_revisions_give_a_verdict(self):
        report = self.compare(self.rounds())
        self.assertEqual(report["reasons"], [])
        # The 23rd of 24 sorted times.
        self.assertEqual(self.p95(report), [526, 526.125])

    def test_a_missing_time_leaves_the_comparison_open(self):
        for role in ROLES:
            for present in (0, 1, 23):
                with self.subTest(role=role, present=present):
                    runs = self.rounds()
                    trials = [t for run in runs[role] for t in run["trials"]]
                    self.assertEqual(len(trials), 24)
                    for trial in trials[present:]:
                        del trial[TIME]
                    report = self.compare(runs)
                    self.assertUnmeasured(report, role)
                    self.assertTrue(any(f"{present} of 24" in reason for reason in report["reasons"]), report["reasons"])

    def test_it_does_not_matter_which_time_is_missing(self):
        for place in range(24):
            with self.subTest(place=place):
                runs = self.rounds()
                del [t for run in runs["candidate"] for t in run["trials"]][place][TIME]
                self.assertUnmeasured(self.compare(runs), "candidate")

    def test_a_value_no_clock_can_give_is_no_time(self):
        for value in (float("nan"), float("inf"), float("-inf"), -1, 0, -0.0, 10 ** 400, "520", "", True, False,
                      None, [], [520], {}):
            for role in ROLES:
                with self.subTest(value=repr(value)[:12], role=role):
                    runs = self.rounds()
                    runs[role][1]["trials"][3][TIME] = value
                    report = self.compare(runs)
                    self.assertUnmeasured(report, role)
                    self.assertTrue(any("23 of 24" in reason for reason in report["reasons"]), report["reasons"])

    def test_a_copied_round_is_no_further_measurement(self):
        for source, target in ((("candidate", 0), ("candidate", 2)), (("reference", 1), ("candidate", 1)),
                               (("reference", 0), ("candidate", 2))):
            with self.subTest(source=source, target=target):
                runs = self.rounds()
                runs[target[0]][target[1]] = copy.deepcopy(runs[source[0]][source[1]])
                self.assertFalse(self.compare(runs)["passed"])

    def test_two_equal_times_are_only_a_coincidence(self):
        runs = self.rounds()
        for role, index, place in (("reference", 0, 1), ("reference", 2, 1), ("candidate", 1, 6)):
            runs[role][index]["trials"][place][TIME] = 512
        self.assertEqual(self.compare(runs)["reasons"], [])

    def test_a_case_run_twice_or_left_out_stops_the_comparison(self):
        def twice(trials): trials[1] = copy.deepcopy(trials[0])
        def left_out(trials): trials.pop()
        def one_more(trials): trials.append(copy.deepcopy(trials[0]))
        def out_of_order(trials): trials.reverse()
        for change in (twice, left_out, one_more, out_of_order):
            with self.subTest(change=change.__name__):
                runs = self.rounds()
                change(runs["candidate"][2]["trials"])
                with self.assertRaisesRegex(ValueError, "frozen case list"):
                    self.compare(runs)

    def test_two_cases_with_one_name_stop_the_comparison(self):
        cases = self.folder / "cases.json"
        listed = json.loads((self.suite / "cases-v1.json").read_text())
        for content in ([], listed + listed[:1]):
            cases.write_text(json.dumps(content))
            with self.assertRaisesRegex(ValueError, "nonempty and unique"):
                self.compare(self.rounds(), pin=None, cases=cases)

    def test_the_hashed_cases_are_the_cases_every_round_runs(self):
        cases = self.folder / "cases.json"
        written = (self.suite / "cases-v1.json").read_text()
        cases.write_text(written)
        self.compare(self.rounds(), cases=cases, meanwhile=lambda: cases.write_text("[]"))
        self.assertEqual(self.programs.cases, [written] * 6)

    def test_both_revisions_get_the_evaluator_that_was_hashed(self):
        evaluator = self.suite / "Sources/FrozenEvaluation/Evaluate.swift"
        written = evaluator.read_text()
        self.compare(self.rounds(), meanwhile=lambda: evaluator.write_text("// edited while the first build ran\n"))
        self.assertEqual(self.programs.sources, [written] * 2)

    def test_a_pin_for_another_evaluator_stops_the_comparison(self):
        pin = self.compare(self.rounds())["evaluatorSHA256"]
        for name in ("Package.swift", "Sources/FrozenEvaluation/Evaluate.swift", "cases-v1.json", "compare.py"):
            with self.subTest(file=name):
                file = self.suite / name
                written = file.read_text()
                file.write_text(written + "\n")
                with self.assertRaisesRegex(ValueError, "independent pin"):
                    self.compare(self.rounds(), pin=pin)
                file.write_text(written)
        self.assertTrue(self.compare(self.rounds(), pin=pin)["passed"])

    def test_both_revisions_answer_the_same_prompts_and_work_by_hand(self):
        for role in ROLES:
            for mode in ("model", "replay"):
                with self.subTest(role=role, mode=mode):
                    count, given = (3, {}) if mode == "model" else (1, {"model": None, "pin": None})
                    runs = self.rounds(count, timed=mode == "model")
                    runs[role][-1]["trials"][4]["prompt"] = "another prompt"
                    self.assertEqual(self.compare(runs, mode=mode, **given)["reasons"],
                                     ["The product versions did not deliver identical synthetic prompts."])
                    runs = self.rounds(count, timed=mode == "model")
                    for run in runs[role]:
                        run["manualFallbackWorks"] = False
                    self.assertEqual(self.compare(runs, mode=mode, **given)["reasons"], ["Manual local fallback failed."])

    def test_the_revisions_take_turns_in_going_first(self):
        self.compare(self.rounds(4))
        self.assertEqual(self.programs.order, [*ROLES, *reversed(ROLES)] * 2)

    def test_a_system_changed_during_the_run_leaves_the_comparison_open(self):
        report = self.compare(self.rounds(), swift=("Swift 6", "Swift 7"))
        self.assertFalse(report["passed"])
        self.assertEqual(report["environment"]["swift"], "Swift 6")

    def test_a_model_without_a_known_version_leaves_the_comparison_open(self):
        for model in (None, "", "  ", "unknown", " Unknown "):
            with self.subTest(model=model):
                report = self.compare(self.rounds(), model=model)
                self.assertEqual(report["reasons"], ["On-device model version not recorded."])

    def test_a_model_that_comes_and_goes_leaves_the_comparison_open(self):
        runs = self.rounds()
        runs["reference"][2]["availability"] = "unavailable: modelNotReady"
        self.assertFalse(self.compare(runs)["passed"])

    def test_the_fixed_limits_stand(self):
        def candidate(report): return report["scores"]["candidate"]["latencyP95Milliseconds"]
        def slow(milliseconds, trials):
            runs = self.rounds()
            for trial in runs["candidate"][2]["trials"][-trials:]:
                milliseconds += 1 / 8
                trial[TIME] = milliseconds
            return self.compare(runs)
        limit = 526 * 1.25 + 100
        self.assertEqual(slow(limit - 1 / 8, 2)["reasons"], [])
        self.assertTrue(slow(limit, 1)["passed"], "one slow time of 24 lies above the 95th percentile")
        over = slow(limit, 2)
        self.assertGreater(candidate(over), limit)
        self.assertIn("25 percent plus 100 ms", over["reasons"][0])
        self.assertFalse(self.compare(self.rounds(2))["passed"], "two rounds stay too few")
        self.assertFalse(self.compare(self.rounds(), pin=None)["passed"], "nobody approves their own evaluator")
        failed = self.rounds()
        failed["candidate"][0]["trials"][5]["status"] = "failed"
        self.assertFalse(self.compare(failed)["passed"])
        error = self.rounds()
        error["reference"][0]["trials"][5].update(status="failed", detail="Inference error: GenerationError")
        self.assertFalse(self.compare(error)["passed"])

    def test_a_replay_reports_no_time_at_all(self):
        for timed in (False, True):
            with self.subTest(timed=timed):
                report = self.compare(self.rounds(1, timed=timed), mode="replay", model=None, pin=None)
                self.assertTrue(report["passed"])
                self.assertEqual(self.p95(report), [None, None])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--source", type=Path, default=SOURCE)
    options, other = parser.parse_known_args()
    SOURCE = options.source
    unittest.main(argv=[__file__, *other])
