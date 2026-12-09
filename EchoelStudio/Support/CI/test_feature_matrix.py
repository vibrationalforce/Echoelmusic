#!/usr/bin/env python3
"""Negative and positive checks for the public Studio feature evidence contract."""
from __future__ import annotations
import copy
import json
import runpy
import unittest
from pathlib import Path

STUDIO = Path(__file__).resolve().parents[2]
NAMESPACE = runpy.run_path(str(Path(__file__).with_name("check_feature_matrix.py")))
VALIDATE = NAMESPACE["validate"]
DATA = json.loads((STUDIO / "FEATURE_MATRIX.json").read_text(encoding="utf-8"))
MD = (STUDIO / "FEATURE_MATRIX.md").read_text(encoding="utf-8")


class StudioMatrixContractTests(unittest.TestCase):
    def test_real_matrix_is_internally_consistent(self):
        self.assertEqual(VALIDATE(DATA, MD), [])

    def test_duplicate_row_id_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][1]["id"] = d["rows"][0]["id"]
        self.assertTrue(any("duplicate" in x for x in VALIDATE(d, MD)))

    def test_unpinned_evidence_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["evidence_ref"] = "nonexistent"
        self.assertTrue(any("unpinned" in x for x in VALIDATE(d, MD)))

    def test_missing_undo_action_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][2]["musician_action"] = ""
        self.assertTrue(any("musician_action" in x for x in VALIDATE(d, MD)))

    def test_unknown_status_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["status"] = "SHIPPED"
        self.assertTrue(any("unsupported evidence status" in x for x in VALIDATE(d, MD)))

    def test_traversal_in_code_owner_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["code_owner"] = "EchoelStudio/../echoelmusic-intern/memory"
        self.assertTrue(any("unsafe" in x for x in VALIDATE(d, MD)))

    def test_unmapped_file_cannot_claim_checked_tree(self):
        d = copy.deepcopy(DATA)
        i = next(i for i, x in enumerate(d["rows"]) if x["code_owner"] == "UNMAPPED_IN_BASELINE")
        d["rows"][i]["ownership_check"] = "PR569_TREE"
        self.assertTrue(any("unmapped owner" in x for x in VALIDATE(d, MD)))

    def test_sibling_code_not_on_integrated_branch(self):
        d = copy.deepcopy(DATA)
        i = next(i for i, x in enumerate(d["rows"]) if x["ownership_check"] == "PR574_TREE")
        d["rows"][i]["ownership_ref"] = "pr569"
        self.assertTrue(any("tree and source SHA" in x for x in VALIDATE(d, MD)))

    def test_missing_markdown_row_fails(self):
        id_ = DATA["rows"][-1]["id"]
        md = "\n".join(line for line in MD.splitlines() if not line.startswith(f"| {id_} |"))
        self.assertTrue(any("Markdown/JSON mismatch" in x for x in VALIDATE(DATA, md)))

    def test_missing_device_evidence_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["device_status"] = "DEVICE_VERIFIED"
        self.assertTrue(any("device claim" in x for x in VALIDATE(d, MD)))


    def test_markdown_must_be_the_rendering_of_the_json(self):
        d = copy.deepcopy(DATA)
        row = d["rows"][0]
        row["feature"] = row["feature"] + " (edited only in JSON)"
        self.assertTrue(any("not the rendering" in x for x in VALIDATE(d, MD)))

    def test_hand_edited_markdown_fails(self):
        md = MD.replace("NEVER_TESTED_ON_RECORD", "DEVICE_VERIFIED", 1)
        self.assertTrue(any("not the rendering" in x for x in VALIDATE(DATA, md)))

    def test_undeclared_dimension_state_fails(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["dimensions"]["automated_tests"]["state"] = "GREEN"
        self.assertTrue(any("not declared" in x for x in VALIDATE(d, MD)))

    def test_current_candidate_cannot_claim_a_device_result(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["dimensions"]["device_host_acceptance"]["current_candidate"] = "PASS"
        self.assertTrue(any("current_candidate must stay NOT_TESTED" in x for x in VALIDATE(d, MD)))

    def test_device_history_entry_needs_build_and_verdict(self):
        d = copy.deepcopy(DATA)
        dev = d["rows"][0]["dimensions"]["device_host_acceptance"]
        dev["history"] = [{"date": "2026-12-01", "build": "latest", "device": "iPhone",
                           "observed": "x", "verdict": "OK"}]
        self.assertTrue(any("numeric build" in x for x in VALIDATE(d, MD)))

    def test_never_tested_contradicts_a_recorded_result(self):
        d = copy.deepcopy(DATA)
        dev = d["rows"][0]["dimensions"]["device_host_acceptance"]
        dev["state"] = "NEVER_TESTED_ON_RECORD"
        dev["history"] = [{"date": "2026-12-01", "build": 10098, "commit": "0" * 9,
                           "device": "iPhone", "observed": "x", "verdict": "PASS"}]
        self.assertTrue(any("contradicts NEVER_TESTED_ON_RECORD" in x for x in VALIDATE(d, MD)))

    def test_missing_owner_path_fails_when_tree_is_given(self):
        d = copy.deepcopy(DATA)
        mapped = next(r for r in d["rows"] if r["ownership_check"] != "UNMAPPED")
        mapped["code_owner"] = "EchoelStudio/Core/Sources/EchoelCore/DoesNotExist.swift"
        self.assertTrue(any("owner path missing" in x for x in VALIDATE(d, MD, STUDIO.parent)))
        self.assertFalse(any("owner path missing" in x for x in VALIDATE(d, MD)))

if __name__ == "__main__":
    unittest.main(verbosity=2)
