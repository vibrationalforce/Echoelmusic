"""Exercise the local release loop without touching GitHub or App Store Connect."""
import io
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import studio_preflight as check

class PreflightTests(unittest.TestCase):
    def result(self, log, code=0):
        with patch.object(check.subprocess, 'run', return_value=subprocess.CompletedProcess([], code, log)):
            return check.run('Core', ['swift', 'test'], True)

    def test_skip_is_visible_and_swift_testing_footer_does_not_replace_xctest(self):
        result = self.result('Executed 4 tests, with 1 test skipped and 0 failures (0 unexpected)\n'
                             'Test run with 0 tests in 0 suites passed after 0.001 seconds.')
        self.assertTrue(result.passed)
        self.assertIn('1 skipped', result.summary)

    def test_empty_missing_failed_or_all_skipped_is_never_green(self):
        for log in ('', 'Executed 0 tests, with 0 failures', 'Executed 1 test, with 1 test skipped and 0 failures',
                    'Executed 1 test, with 0 failures\nExecuted 7 tests, with 1 failure'):
            with self.subTest(log=log):
                self.assertFalse(self.result(log).passed)
        self.assertFalse(self.result('Executed 7 tests, with 0 failures', 1).passed)

    def test_preflight_stops_before_swift_on_failure(self):
        with patch.object(check, 'batch', return_value=False) as batch, patch.object(sys, 'argv', ['preflight']):
            self.assertEqual(self.quiet_main(), 1)
            self.assertEqual(batch.call_count, 1)

    def test_full_runs_all_packages_and_propagates_any_failure(self):
        with patch.object(check, 'batch', side_effect=[True, False]) as batch, patch.object(sys, 'argv', ['preflight', '--workers', '1']):
            self.assertEqual(self.quiet_main(), 1)
            tasks, workers = batch.call_args.args
            self.assertEqual([name for name, *_ in tasks], ['Core', 'DSP', 'Engine'])
            self.assertEqual(workers, 1)
            for _, command, package in tasks:
                self.assertEqual(command[:2], ['swift', 'test'])
                self.assertNotIn('--filter', command)
                self.assertTrue(package)

    def test_quick_is_explicit_and_never_dispatches_a_build(self):
        with patch.object(check, 'batch', return_value=True) as batch, patch.object(sys, 'argv', ['preflight', '--quick']):
            self.assertEqual(self.quiet_main(), 0)
            tasks, workers = batch.call_args.args
            self.assertEqual(len(tasks), 1)
            self.assertEqual(workers, 1)
            self.assertEqual(tasks[0][1][:2], ['swift', 'test'])
            self.assertIn('StudioFeatureIndexTests', tasks[0][1][-1])

    @staticmethod
    def quiet_main():
        with patch.object(sys, 'stdout', io.StringIO()):
            return check.main()

if __name__ == '__main__':
    unittest.main()
