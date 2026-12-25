#!/usr/bin/env python3
"""Negative and positive checks for the public Studio feature evidence contract."""
from __future__ import annotations
import copy
import subprocess
import json
import re
import runpy
import unittest
from pathlib import Path

STUDIO = Path(__file__).resolve().parents[2]
NAMESPACE = runpy.run_path(str(Path(__file__).with_name("check_feature_matrix.py")))
VALIDATE = NAMESPACE["validate"]
DATA = json.loads((STUDIO / "FEATURE_MATRIX.json").read_text(encoding="utf-8"))
MD = (STUDIO / "FEATURE_MATRIX.md").read_text(encoding="utf-8")


class StudioMatrixContractTests(unittest.TestCase):
    def test_control_references_match_the_reviewed_actions(self):
        # A line can still be a valid button after moving to the wrong action.
        # Review these independently of the line numbers and generated Markdown.
        anchors = {
            26: ("Label(status ?? prompt", "Map Pan", "Map Level"),
            34: ("Retry Camera Pulse",),
            97: ("Export EDL for Resolve", "Export for Resolve (OTIO)"),
            126: ("Field on External Display",),
            131: ("Audio Unit Instrument", "Search Plugins", "Full Size Interface", "Save Preset"),
            134: ("Arpeggiator", 'Picker("Rate"'),
            135: ("Wavetable from File", "Built-in Shapes"),
            136: ('Picker("Play On"',),
            137: ("Lowest Note",),
            138: ("Click Level", "Count-in"),
            139: ("StudioPlace.tempoCalculator.title", 'Button("Tap"'),
            140: ("Add at Playhead Bar", "Add Time Signature at Playhead Bar"),
            141: ("Follow Pulse (Flow)",),
            142: ("Headphone Offset",),
            143: ("Show Render Load",),
            144: ("Tone System", "Enter A4 Frequency"),
            145: ("StudioPlace.findKey.title", "Use for Song"),
            146: ("Use Style",),
            147: ("Cycle Tones", "Tune the Song"),
            148: ("Legato", "Quantize to"),
            149: ("Euclidean Rhythm", "Rotate Later"),
            150: ("MIDI Learn",),
            151: ("Follow MIDI Clock", "Chase MTC"),
            152: ('"Network MIDI"', "Network Hosts"),
            153: ("Live MIDI Thru",),
            154: ("Share Clip MIDI",),
            155: ("Unfold Takes", "Use the Whole Take"),
            156: ('.accessibilityLabel("Loop")',),
            157: ("Warp Mode", 'tempoButton("Halve"'),
            158: ("Snap to Hits",),
            159: ("Add Marker at Playhead", "Rename Marker"),
            160: ("Follow Playhead",),
            161: ("Make Unique", "Consolidate"),
            162: ("Convert to MIDI",),
            163: ('Button("Similar"', 'Button("Import"'),
            164: ("Listen to", "Import Audio File", "Use Sample"),
            165: ("White Balance", "Switch Camera"),
            166: ("From Photos", "From Files"),
            167: ("Auto Enhance", "Match Color"),
            168: ("Analyse Mix",),
            169: ("Mastering Style",),
            170: ("Vocal Chain",),
            171: ("Export Spatial Headphone Mix (WAV)",),
            172: ("$meterName", "$meterName"),
            173: ("Kaleidoscope", "Blend With"),
            174: ("Export for Resolve (OTIO)",),
            175: ("Export Subtitles (SRT)", "Export Subtitles (WebVTT)"),
            176: ("Share Song without Recorded Body Data", "Share Song Including Recorded Phone Motion"),
            177: ("Render DMX", "Share DMX (CSV)"),
            178: ('= "Play"', '= "Set Tempo"'),
            179: ("Run Self-Test", "Share Report"),
            180: ("StudioPlace.learn.title",),
            181: (".accessibilityAction(.magicTap)",),
            182: ('.keyboardShortcut("a", modifiers: .command)', '.keyboardShortcut("v", modifiers: .command)'),
        }
        pins = {int(row["id"][3:]): row["entry_pin"]["found"] for row in DATA["rows"]
                if (row.get("entry_pin") or {}).get("verdict") == "DOOR_ONLY"}
        self.assertEqual(pins.keys(), anchors.keys())
        for number, expected in anchors.items():
            doors = NAMESPACE["DOOR"].findall(pins[number])
            with self.subTest(feature=f"ST-{number:03d}"):
                self.assertEqual(len(doors), len(expected))
                self.assertEqual(len(doors), len(set(doors)))
                for (path, line), anchor in zip(doors, expected):
                    source = (STUDIO / path).read_text(encoding="utf-8").splitlines()
                    self.assertTrue(1 <= int(line) <= len(source))
                    code = source[int(line) - 1].split("//", 1)[0]
                    self.assertIn(anchor, code, f"{path}:{line} no longer points to {anchor}")

    def test_numeric_links_keep_the_complete_label(self):
        link = NAMESPACE["evidence_link"]
        pins = DATA["provenance_refs"]
        for label, number in (("pr631WorkstationHost", "631"), ("pr739Pulse", "739"), ("pr601", "601")):
            with self.subTest(label=label):
                result = link(label, {label: "a" * 40})
                self.assertEqual(result, f"[{label}](https://github.com/vibrationalforce/Echoelmusic/pull/{number})")
        targets = re.findall(r"\[(pr[^\]]+)\]\(https://github.com/vibrationalforce/Echoelmusic/pull/([^)]+)\)", MD)
        labels = [r["evidence_ref"] for r in DATA["rows"] if r["evidence_ref"] != "main"]
        self.assertCountEqual([key for key, _ in targets], labels)
        for key, number in targets:
            self.assertRegex(number, r"^[1-9][0-9]*$")
            self.assertEqual(number, re.match(r"pr([0-9]+)", key)[1])
            self.assertIn(link(key, pins), MD)

    def test_invalid_or_unpinned_labels_cannot_render(self):
        link = NAMESPACE["evidence_link"]
        for key in ("", "pr", "pr0", "pr01", "pr١", "pr62/x", "pr20#top", "pr5\n", "prX", "main1", None, 1):
            with self.subTest(key=key), self.assertRaises(ValueError):
                link(key, {key: "f"*40})
        for pins in ({}, {"pr1": None}, {"pr1": "g"*40}, {"pr1": "a"*39}, {"pr1": 10**39}):
            with self.assertRaises(ValueError):
                link("pr1", pins)
        data = copy.deepcopy(DATA)
        data["rows"][0]["evidence_ref"] = []
        self.assertTrue(any("unpinned" in error for error in VALIDATE(data, MD)))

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
        self.assertTrue(any("integer TestFlight build" in x for x in VALIDATE(d, MD)))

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

    def _row_with_history(self, d):
        return next(r for r in d["rows"] if r["dimensions"]["device_host_acceptance"]["history"])

    def test_device_result_build_as_text_fails(self):
        d = copy.deepcopy(DATA)
        self._row_with_history(d)["dimensions"]["device_host_acceptance"]["history"][0]["build"] = "10088"
        self.assertTrue(any("integer TestFlight build" in x for x in VALIDATE(d, MD)))

    def test_device_result_with_free_text_date_fails(self):
        d = copy.deepcopy(DATA)
        self._row_with_history(d)["dimensions"]["device_host_acceptance"]["history"][0]["date"] = "whenever"
        self.assertTrue(any("YYYY-MM-DD" in x for x in VALIDATE(d, MD)))

    def test_device_result_with_a_made_up_commit_fails(self):
        d = copy.deepcopy(DATA)
        self._row_with_history(d)["dimensions"]["device_host_acceptance"]["history"][0]["commit"] = "abc123"
        self.assertTrue(any("full SHA or UNMEASURED" in x for x in VALIDATE(d, MD)))

    def test_device_state_must_follow_the_last_result(self):
        d = copy.deepcopy(DATA)
        dev = self._row_with_history(d)["dimensions"]["device_host_acceptance"]
        dev["history"][-1]["verdict"] = "FAIL"
        dev["state"] = "PASS_EARLIER_BUILD"
        self.assertTrue(any("does not follow the last result" in x for x in VALIDATE(d, MD)))

    def test_legacy_device_verified_cannot_stand_for_an_untested_candidate(self):
        d = copy.deepcopy(DATA)
        d["rows"][0]["device_status"] = "DEVICE_VERIFIED"
        d["rows"][0]["device_evidence"] = "anything"
        self.assertTrue(any("never tested on a device" in x for x in VALIDATE(d, MD)))

    def test_a_found_door_must_exist_in_the_tree(self):
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"] if (r.get("entry_pin") or {}).get("verdict") == "DOOR_ONLY")
        row["entry_pin"]["found"] = "door=App/Views/StudioView.swift:999999"
        self.assertTrue(any("does not exist in this tree" in x for x in VALIDATE(d, MD, STUDIO.parent)))
        self.assertEqual(VALIDATE(DATA, MD, STUDIO.parent), [])

    def _with_history(self, entries):
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"] if r["dimensions"]["device_host_acceptance"]["history"])
        row["dimensions"]["device_host_acceptance"]["history"] = entries
        row["dimensions"]["device_host_acceptance"]["state"] = "PASS_EARLIER_BUILD"
        return d

    def _entry(self, **over):
        e = {"date": "2026-11-06", "build": 10063, "commit": "UNMEASURED", "device": "iPhone",
             "verdict": "PASS", "observed": "played"}
        e.update(over)
        return e

    def test_a_build_newer_than_any_uploaded_build_fails(self):
        d = self._with_history([self._entry(build=99999)])
        self.assertTrue(any("newer than the newest VALID build" in x for x in VALIDATE(d, MD)))

    def test_a_result_dated_after_the_snapshot_fails(self):
        d = self._with_history([self._entry(date="2031-01-01")])
        self.assertTrue(any("after the snapshot" in x for x in VALIDATE(d, MD)))

    def test_results_out_of_build_order_fail(self):
        d = self._with_history([self._entry(build=10070), self._entry(build=10063)])
        self.assertTrue(any("not in build order" in x for x in VALIDATE(d, MD)))

    def test_a_result_from_a_commit_that_cut_no_build_fails(self):
        head = subprocess.run(["git", "-C", str(STUDIO), "rev-list", "-1", "HEAD", "--", ":/docs/index.html"],
                              capture_output=True, text=True).stdout.strip()
        if len(head) != 40:
            self.skipTest("no git history in this checkout")
        d = self._with_history([self._entry(commit=head)])
        self.assertTrue(any("changed EchoelStudio/RELEASE" in x for x in VALIDATE(d, MD, STUDIO.parent)))

    def test_a_door_line_without_label_text_fails(self):
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"] if (r.get("entry_pin") or {}).get("verdict") == "DOOR_ONLY")
        row["entry_pin"]["found"] = "door=App/Views/StudioView.swift:1"
        self.assertTrue(any("carries no label text" in x for x in VALIDATE(d, MD, STUDIO.parent)))

    def test_a_page_title_is_not_a_door(self):
        page = "App/Documents/EarlierTakeImportView.swift"
        lines = (STUDIO / page).read_text(encoding="utf-8").splitlines()
        n = next(i for i, l in enumerate(lines, 1) if l.strip().startswith('.navigationTitle("'))
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"] if (r.get("entry_pin") or {}).get("verdict") == "DOOR_ONLY")
        row["entry_pin"]["found"] = f"door={page}:{n}"
        self.assertTrue(any("not a door the musician" in x for x in VALIDATE(d, MD, STUDIO.parent)))

    def test_a_draft_only_row_cannot_be_on_main(self):
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"] if r["dimensions"]["implementation"]["state"] == "OWNER_PATH_ON_MAIN")
        row["status"] = "DRAFT_ONLY"
        self.assertTrue(any("draft-only row" in x for x in VALIDATE(d, MD)))

    def test_a_host_test_is_not_linux_ci(self):
        host = next((STUDIO / "Engine/Tests/EchoelHostTests").glob("*Tests.swift"))
        d = copy.deepcopy(DATA)
        row = next(r for r in d["rows"]
                   if r["dimensions"]["automated_tests"]["state"] == "LINUX_CI_PASS_ON_CANDIDATE")
        row["dimensions"]["automated_tests"]["classes"].append(host.stem)
        self.assertTrue(any("not a test the Linux CI job runs" in x for x in VALIDATE(d, MD, STUDIO.parent)))


if __name__ == "__main__":
    unittest.main(verbosity=2)
