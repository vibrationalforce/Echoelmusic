import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from studio_testflight_request import checked, read_request, select


class AccessRequestTests(unittest.TestCase):
    def test_manual_uses_only_validated_inputs(self):
        self.assertEqual(select('workflow_dispatch', Path('absent'), '10101', '1.0'), ('10101', '1.0'))

    def test_push_uses_file_not_manual_inputs(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'request.json'
            path.write_text(json.dumps({'build': '10101', 'version': '1.0', 'request_id': 'a-1'}))
            self.assertEqual(select('push', path, '1', '9.9'), ('10101', '1.0'))

    def test_pr_cannot_select_live_request(self):
        with self.assertRaises(ValueError):
            select('pull_request', Path('absent'), '10101', '1.0')

    def test_newline_and_expression_inputs_rejected(self):
        for build, version in [('10101\nunsafe=x', '1.0'), ('10101', '1.0\nunsafe=x'),
                               ('$(command)', '1.0'), ('10101', '1.0; command'), (10101, '1.0'),
                               ('1' * 13, '1.0'), ('10101', '1.0.0.0')]:
            with self.subTest(build=build, version=version), self.assertRaises(ValueError):
                checked(build, version)

    def test_invalid_request_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'request.json'
            good = {'build': '10101', 'version': '1.0', 'request_id': 'a-1'}
            for data in [{**good, 'group': 'other'}, {**good, 'request_id': 'bad\nname'},
                         {**good, 'build': 10101}, {'build': '10101'}, []]:
                path.write_text(json.dumps(data))
                with self.subTest(data=data), self.assertRaises(ValueError):
                    read_request(path)
            path.write_bytes(b' ' * 4097)
            with self.assertRaises(ValueError):
                read_request(path)


if __name__ == '__main__':
    unittest.main()
