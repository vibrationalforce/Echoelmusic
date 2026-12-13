"""Regression cases for the local Studio test-to-action report."""
from copy import deepcopy
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from studio_action_evidence import collect, parse_log, read_matrix


def suite(name):
    return f"""Test Suite 'All tests' started at 2026-12-13
Test Case '{name}Tests.testSong' passed (0.001 seconds)
Test Case '{name}Tests.testHardware' skipped (0.0 seconds)
Test Suite 'All tests' passed at 2026-12-13
 Executed 2 tests, with 1 test skipped and 0 failures (0 unexpected) in 0.1 seconds
Test run with 0 tests in 0 suites passed after 0.001 seconds.
""".encode()


class ActionEvidenceTests(unittest.TestCase):
    def test_refuses_partial_retried_failed_or_inconsistent_logs(self):
        full = suite('FlowTempo')
        for raw in (b'', full + full, full[:135], full.replace(b'All tests', b'Selected tests'),
                    full + b'error: test process exited with unexpected signal code 6\n',
                    full + '✘ Test run with 1 test failed after 1 second.\n'.encode(),
                    full.replace(b'0 failures', b'1 failure'), full.replace(b'passed (', b'failed ('),
                    full.replace(b'testHardware', b'testSong'), full.replace(b'2 tests', b'3 tests'),
                    full.replace(b'1 test skipped', b'2 tests skipped').replace(b'passed (', b'skipped (')):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                parse_log(raw)

    def test_reads_the_matrix_at_the_supplied_revision(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'EchoelStudio/FEATURE_MATRIX.json'
            path.parent.mkdir()
            path.write_bytes(b'{"rows":[]}')
            subprocess.run(['git', 'init', '-q'], cwd=root, check=True)
            subprocess.run(['git', 'add', '.'], cwd=root, check=True)
            subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                            '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Fixture'], cwd=root, check=True)
            revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
            path.write_bytes(b'{}')
            self.assertEqual(read_matrix(revision, root), b'{"rows":[]}')
            with self.assertRaises(ValueError):
                read_matrix('HEAD', root)

    def test_related_suites_cannot_change_release_history_or_device_verdicts(self):
        matrix = dict(snapshot_date='2026-12-12', rows=[
            dict(id=key, dimensions=dict(automated_tests=dict(state='NOT_TRACED', classes=[]),
                                         device_host_acceptance=dict(state='FAIL_EARLIER_BUILD')))
            for key in ('ST-141', 'ST-164', 'ST-155', 'ST-063')])
        original = deepcopy(matrix)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for package, name in [('Core', 'FlowTempo'), ('DSP', 'GrooveAndCycle'), ('Engine', 'TakeCompPlayback')]:
                (root / (package + '.log')).write_bytes(suite(name))
            report = collect(matrix, root, 'a' * 40)
            self.assertEqual(original, matrix)
            self.assertEqual(report['packages']['Core']['skipped'], ['FlowTempoTests.testHardware'])
            actions = report['actions']
            self.assertEqual(actions['ST-141']['related_cases'], {'FlowTempoTests': ['testSong']})
            self.assertEqual(actions['ST-155']['related_cases'], {'TakeCompPlaybackTests': ['testSong']})
            self.assertEqual(actions['ST-164']['related_cases'], {})
            self.assertEqual(actions['ST-063']['related_cases'], {}, 'the groove method filter must match')
            (root / 'DSP.log').write_bytes(suite('SamplerFileChoice'))
            updated = collect(matrix, root, 'a' * 40)['actions']
            self.assertEqual(updated['ST-164']['related_cases'], {'SamplerFileChoiceTests': ['testSong']})
            self.assertEqual(matrix, original)
            with self.assertRaises(ValueError):
                collect(matrix, root, 'short')
            (root / 'DSP.log').write_bytes(suite('FlowTempo'))
            with self.assertRaises(ValueError):
                collect(matrix, root, 'a' * 40)


if __name__ == '__main__':
    unittest.main()
