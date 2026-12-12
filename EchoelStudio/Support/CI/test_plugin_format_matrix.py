"""Regression cases for integration of per-action evidence and AU identifiers."""
from copy import deepcopy
import json
import plistlib
import unittest

from check_plugin_format_matrix import STUDIO, validate


class FormatTests(unittest.TestCase):
    def setUp(self):
        self.target = json.loads((STUDIO / 'PLUGIN_FORMAT_MATRIX.json').read_text())
        self.ledger = json.loads((STUDIO / 'FEATURE_MATRIX.json').read_text())
        plist = plistlib.loads((STUDIO / 'Plugins/AUv3/Info.plist').read_bytes())
        self.units = plist['NSExtension']['NSExtensionAttributes']['AudioComponents']

    def issues(self):
        return validate(self.target, self.ledger, self.units)

    def test_inventory(self):
        self.assertEqual(self.issues(), [])

    def test_new_action_requires_mapping(self):
        self.ledger['rows'].append({'id': 'ST-999'})
        self.assertIn("missing, extra or duplicate feature mapping", self.issues())

    def test_duplicate_assignment(self):
        groups = self.target['families']
        groups[0]['actions'].append(groups[-1]['actions'][0])
        self.assertIn("missing, extra or duplicate feature mapping", self.issues())

    def test_duplicate_identity_even_if_registry_and_target_agree(self):
        for entries in [self.units, self.target['products']]:
            copy = deepcopy(entries[0])
            copy['name'] += ' renamed'
            entries.append(copy)
        self.assertIn("AudioComponents registry mismatch", self.issues())

    def test_proposed_module_must_stay_unregistered(self):
        self.target['proposed'][0]['status'] = 'AVAILABLE'
        self.assertIn("unproven proposed identity or invalid family", self.issues())

    def test_wrong_snapshot(self):
        self.target['source']['feature_snapshot'] = '2026-12-09'
        self.assertIn("feature snapshot or combined source revision mismatch", self.issues())

    def test_missing_au_or_unknown_adapter(self):
        for formats in [[], ['VST3'], ['AUv3', 'unknown'], ['AUv3', 'AUv3']]:
            self.target['products'][0]['target_formats'] = formats
            self.assertIn("invalid source or format claim", self.issues())


if __name__ == '__main__':
    unittest.main()
