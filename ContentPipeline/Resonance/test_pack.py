import base64
import hashlib
import json
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

import pack


class PackagingTests(unittest.TestCase):
    def test_self_contained_offline_file(self):
        html = pack.bundle()
        self.assertIn("connect-src 'none'", html)
        self.assertNotIn("'unsafe-inline'", html)
        self.assertNotIn('script src=', html)
        self.assertNotIn('stylesheet', html)
        sources = re.findall('<(?:script|style)>(.*?)</(?:script|style)>', html, flags=re.DOTALL)
        self.assertEqual(len(sources), 5)
        for text in sources:
            self.assertEqual(html.count(pack.csp(text)), 1)
        self.assertEqual(html, pack.bundle())

    def test_ambiguous_marker_rejected(self):
        for text in ('missing', 'xx'):
            with self.assertRaises(ValueError):
                pack.once(text, 'x', 'new')

    def test_source_pins_fail_closed(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            (folder / 'assistant.html').write_text('unexpected change')
            with patch.object(pack, 'REVIEWED', {'template': ('assistant.html', 'f' * 64)}):
                with self.assertRaisesRegex(ValueError, 'Review the changed file'):
                    pack.assistant(folder, pack.bundle())

    def test_source_path_must_stay_local(self):
        with tempfile.TemporaryDirectory() as work:
            with patch.object(pack, 'REVIEWED', {'template': ('../other.html', 'a' * 64)}):
                with self.assertRaisesRegex(ValueError, 'outside checkout'):
                    pack.assistant(Path(work), pack.bundle())


def verify_integrated(file, root):
    html = file.read_text(encoding='utf-8')
    match = re.search(r'<script id="pack" type="application/json">(.*?)</script>', html)
    data = json.loads(match.group(1))
    assert set(data) == {'mixer', 'rehearsal', 'monitor', 'breathLab'}
    assert base64.b64decode(data['breathLab'], validate=True) == pack.bundle().encode()
    for name in ('mixer', 'rehearsal', 'monitor'):
        digest = hashlib.sha256(base64.b64decode(data[name], validate=True)).hexdigest()
        assert digest == pack.REVIEWED[name][1]
    assert html == pack.assistant(root, pack.bundle())


if __name__ == '__main__':
    unittest.main()
