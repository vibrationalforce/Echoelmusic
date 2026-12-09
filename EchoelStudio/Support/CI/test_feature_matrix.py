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


    def test_markdown_status_must_match_json(self):
        d = copy.deepcopy(DATA)
        row = d["rows"][0]
        row["status"] = "PROPOSED" if row["status"] != "PROPOSED" else "DRAFT_ONLY"
        self.assertTrue(any("status differs" in x for x in VALIDATE(d, MD)))

    def test_missing_owner_path_fails_when_tree_is_given(self):
        d = copy.deepcopy(DATA)
        mapped = next(r for r in d["rows"] if r["ownership_check"] != "UNMAPPED")
        mapped["code_owner"] = "EchoelStudio/Core/Sources/EchoelCore/DoesNotExist.swift"
        self.assertTrue(any("owner path missing" in x for x in VALIDATE(d, MD, STUDIO.parent)))
        self.assertFalse(any("owner path missing" in x for x in VALIDATE(d, MD)))

if __name__ == "__main__":
    unittest.main(verbosity=2)
