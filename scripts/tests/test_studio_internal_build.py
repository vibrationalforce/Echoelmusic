"""Offline ASC guard tests. With Ruby, exercise the actual CLI with in-memory replies.

Run from the repository root with: python3 scripts/tests/test_studio_internal_build.py -v
Use --source PATH for an alternate checkout. Use --require-ruby to reject skips.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from urllib.parse import parse_qs, urlsplit

SOURCE = Path(__file__).resolve().parents[1] / "asc-build-state.rb"
RUBY = shutil.which("ruby")
# No caller credentials, Apple SDK, signing library, sockets or wall-clock sleeps.
# Object.prepend takes precedence over the script's top-level get and sleep.
DOUBLE = """
require 'json'
module ASCOffline
  def get(path)
    File.open('queries', 'a') { |io| io.puts path }
    @replies ||= JSON.parse(File.read('replies'))
    @replies.length > 1 ? @replies.shift : @replies.fetch(0)
  end
  def sleep(seconds)
    raise 'Unexpected polling delay' unless seconds == 45
    0
  end
end
Object.prepend(ASCOffline)
"""


def response(*entries):
    return [200, json.dumps({"data": list(entries)})]


def build(number, state):
    return {"id": "test", "attributes": {"version": number, "processingState": state}}


PREVIOUS = response(build("10104", "VALID"))
EMPTY = response()
BAD = [[403, "{}"], [500, "{}"], [200, "{"], [200, "{}"], [200, '{"data":null}']]


@unittest.skipUnless(RUBY, "Ruby runtime missing")
class OfflineCLI(unittest.TestCase):
    def invoke(self, args, replies, code, message, queries):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            (folder / "net").mkdir()
            # Empty stand-ins make the real request and signing paths unusable.
            for lib in ("jwt.rb", "openssl.rb", "net/http.rb"):
                (folder / lib).touch()
            (folder / "double.rb").write_text(DOUBLE)
            (folder / "replies").write_text(json.dumps(replies))
            trace = folder / "queries"
            trace.touch()
            env = dict(PATH=os.defpath, HOME=work, APP_ID="offline", ASC_ISSUER_ID="test",
                       ASC_KEY_ID="test", ASC_KEY_CONTENT="BEGIN PRIVATE KEY fixture header only")
            run = subprocess.run([RUBY, "-I", work, "-r", str(folder / "double.rb"), str(SOURCE.resolve()), *args],
                                 cwd=work, env=env, capture_output=True, text=True, timeout=8)
            log = run.stdout + run.stderr
            self.assertEqual(run.returncode, code, log)
            self.assertIn(message, log)
            self.assertNotIn(env["ASC_KEY_CONTENT"], log)
            paths = trace.read_text().splitlines()
            self.assertEqual(len(paths), len(queries), log)
            for path, query in zip(paths, queries):
                self.assertEqual(urlsplit(path).path, "/v1/builds")
                expected = {"filter[app]": ["offline"], "filter[preReleaseVersion.version]": ["1.0"],
                            "filter[preReleaseVersion.platform]": ["IOS"], "limit": ["1"]}
                expected.update({"sort": ["-uploadedDate"]} if query == "latest" else {"filter[version]": [query]})
                self.assertEqual(parse_qs(urlsplit(path).query, keep_blank_values=True, strict_parsing=True), expected)

    def test_only_valid_latest_predecessor_and_free_number(self):
        args = ["preflight-internal", "10105"]
        self.invoke(args, [PREVIOUS, EMPTY], 0, "no 10105 is visible", ["latest", "10105"])
        for entry in [EMPTY, response(build("10103", "VALID")), response(build("10106", "VALID")),
                      response({}), response(build("10104", "PROCESSING")), response(build("10104", "INVALID")),
                      response(build("10104", "FAILED")), response(build("10104", "VALID"), {})]:
            with self.subTest(entry=entry):
                self.invoke(args, [entry, EMPTY], 1, "Expected 10104", ["latest"])

    def test_occupied_number_even_when_not_valid(self):
        for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
            with self.subTest(state=state):
                self.invoke(["preflight-internal", "10105"], [PREVIOUS, response(build("10105", state))],
                            1, "already present", ["latest", "10105"])

    def test_bad_responses_never_authorize(self):
        for error in BAD:
            with self.subTest(error=error):
                args = ["preflight-internal", "10105"]
                self.invoke(args, [error], 1, "Cannot verify", ["latest"])
                self.invoke(args, [PREVIOUS, error], 1, "Cannot verify", ["latest", "10105"])

    def test_unknown_numbers_rejected_before_query(self):
        for number in ("", "10101", "10111", "10110 ", "10110x", "10109 ", "10109x", "10108 ", "10108x", "10107 ", "10107x", "10105 ", "10105x", "10106 ", "10106x"):
            with self.subTest(number=number):
                self.invoke(["preflight-internal", number], [], 1, "Not a reserved", [])

    def test_10106_needs_valid_10105_and_an_explicitly_empty_slot(self):
        args = ["preflight-internal", "10106"]
        previous = response(build("10105", "VALID"))
        queries = ["latest", "10106"]
        self.invoke(args, [previous, EMPTY], 0, "no 10106 is visible", queries)
        for entry in (PREVIOUS, EMPTY, response(build("10105", "PROCESSING")),
                      response(build("10105", "INVALID")), response(build("10106", "VALID"))):
            with self.subTest(entry=entry):
                self.invoke(args, [entry], 1, "Expected 10105", ["latest"])
        for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
            with self.subTest(state=state):
                self.invoke(args, [previous, response(build("10106", state))], 1, "already present", queries)
        for error in BAD:
            with self.subTest(error=error):
                self.invoke(args, [previous, error], 1, "Cannot verify", queries)

    def test_10106_wait_needs_one_matching_valid_ios_build(self):
        args = ["wait", "10106", "1.0"]
        current = build("10106", "VALID")
        self.invoke(args, [EMPTY, response(build("10106", "PROCESSING")), response(current)],
                    0, "state=VALID", ["10106"] * 3)
        for reply in (response(build("10105", "VALID")), response(current, current)):
            self.invoke(args, [reply], 1, "Unconfirmed internal build number", ["10106"])
        for state in ("FAILED", "INVALID"):
            self.invoke(args, [response(build("10106", state))], 1, "is " + state, ["10106"])
        self.invoke(args, [EMPTY], 1, "remains unconfirmed", ["10106"] * 40)

    def test_10107_requires_valid_10105_and_both_numbers_explicitly_empty(self):
        args = ["preflight-internal", "10107"]
        previous = response(build("10105", "VALID"))
        queries = ["latest", "10106", "10107"]
        self.invoke(args, [previous, EMPTY, EMPTY], 0, "no 10107 is visible", queries)
        for entry in (PREVIOUS, EMPTY, response(build("10106", "VALID")), response({}),
                      response(build("10105", "PROCESSING")), response(build("10105", "FAILED")),
                      response(build("10105", "INVALID")), response(build("10107", "VALID")),
                      response(build("10105", "VALID"), build("10105", "VALID"))):
            with self.subTest(entry=entry):
                self.invoke(args, [entry], 1, "Expected 10105", ["latest"])
        for index, number in enumerate(("10106", "10107"), start=1):
            prefix = [previous] + [EMPTY] * (index - 1)
            for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
                with self.subTest(number=number, state=state):
                    self.invoke(args, prefix + [response(build(number, state))],
                                1, "already present", queries[:index + 1])
        for error in BAD:
            for index in range(len(queries)):
                with self.subTest(error=error, index=index):
                    replies = [previous, EMPTY][:index] + [error]
                    self.invoke(args, replies, 1, "Cannot verify", queries[:index + 1])

    def test_10107_wait_needs_one_matching_valid_ios_build(self):
        args = ["wait", "10107", "1.0"]
        current = build("10107", "VALID")
        self.invoke(args, [EMPTY, response(build("10107", "PROCESSING")), response(current)],
                    0, "state=VALID", ["10107"] * 3)
        for reply in (response(build("10106", "VALID")), response(current, current)):
            self.invoke(args, [reply], 1, "Unconfirmed internal build number", ["10107"])
        for state in ("FAILED", "INVALID"):
            self.invoke(args, [response(build("10107", state))], 1, "is " + state, ["10107"])
        self.invoke(args, [EMPTY], 1, "remains unconfirmed", ["10107"] * 40)

    def test_10108_requires_valid_10107_as_latest_and_both_numbers_explicitly_empty(self):
        args = ["preflight-internal", "10108"]
        previous = response(build("10107", "VALID"))
        queries = ["latest", "10106", "10108"]
        self.invoke(args, [previous, EMPTY, EMPTY], 0, "no 10108 is visible", queries)
        for entry in (PREVIOUS, EMPTY, response(build("10105", "VALID")), response(build("10106", "VALID")),
                      response({}), response(build("10107", "PROCESSING")), response(build("10107", "FAILED")),
                      response(build("10107", "INVALID")), response(build("10108", "VALID")),
                      response(build("10107", "VALID"), build("10107", "VALID"))):
            with self.subTest(entry=entry):
                self.invoke(args, [entry], 1, "Expected 10107", ["latest"])
        for index, number in enumerate(("10106", "10108"), start=1):
            prefix = [previous] + [EMPTY] * (index - 1)
            for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
                with self.subTest(number=number, state=state):
                    self.invoke(args, prefix + [response(build(number, state))],
                                1, "already present", queries[:index + 1])
        for error in BAD:
            for index in range(len(queries)):
                with self.subTest(error=error, index=index):
                    replies = [previous, EMPTY][:index] + [error]
                    self.invoke(args, replies, 1, "Cannot verify", queries[:index + 1])

    def test_10108_wait_needs_one_matching_valid_ios_build(self):
        args = ["wait", "10108", "1.0"]
        current = build("10108", "VALID")
        self.invoke(args, [EMPTY, response(build("10108", "PROCESSING")), response(current)],
                    0, "state=VALID", ["10108"] * 3)
        for reply in (response(build("10107", "VALID")), response(current, current)):
            self.invoke(args, [reply], 1, "Unconfirmed internal build number", ["10108"])
        for state in ("FAILED", "INVALID"):
            self.invoke(args, [response(build("10108", state))], 1, "is " + state, ["10108"])
        for reply in (EMPTY, response(build("10108", "PROCESSING")), [503, "{}"]):
            with self.subTest(reply=reply):
                self.invoke(args, [reply], 1, "remains unconfirmed", ["10108"] * 40)

    def test_10109_requires_valid_10108_as_latest_and_both_numbers_explicitly_empty(self):
        args = ["preflight-internal", "10109"]
        previous = response(build("10108", "VALID"))
        queries = ["latest", "10106", "10109"]
        self.invoke(args, [previous, EMPTY, EMPTY], 0, "no 10109 is visible", queries)
        for entry in (PREVIOUS, EMPTY, response(build("10105", "VALID")), response(build("10106", "VALID")),
                      response({}), response(build("10108", "PROCESSING")), response(build("10108", "FAILED")),
                      response(build("10108", "INVALID")), response(build("10109", "VALID")),
                      response(build("10108", "VALID"), build("10108", "VALID"))):
            with self.subTest(entry=entry):
                self.invoke(args, [entry], 1, "Expected 10108", ["latest"])
        for index, number in enumerate(("10106", "10109"), start=1):
            prefix = [previous] + [EMPTY] * (index - 1)
            for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
                with self.subTest(number=number, state=state):
                    self.invoke(args, prefix + [response(build(number, state))],
                                1, "already present", queries[:index + 1])
        for error in BAD:
            for index in range(len(queries)):
                with self.subTest(error=error, index=index):
                    replies = [previous, EMPTY][:index] + [error]
                    self.invoke(args, replies, 1, "Cannot verify", queries[:index + 1])

    def test_10109_wait_needs_one_matching_valid_ios_build(self):
        args = ["wait", "10109", "1.0"]
        current = build("10109", "VALID")
        self.invoke(args, [EMPTY, response(build("10109", "PROCESSING")), response(current)],
                    0, "state=VALID", ["10109"] * 3)
        for reply in (response(build("10108", "VALID")), response(current, current)):
            self.invoke(args, [reply], 1, "Unconfirmed internal build number", ["10109"])
        for state in ("FAILED", "INVALID"):
            self.invoke(args, [response(build("10109", state))], 1, "is " + state, ["10109"])
        for reply in (EMPTY, response(build("10109", "PROCESSING")), [503, "{}"]):
            with self.subTest(reply=reply):
                self.invoke(args, [reply], 1, "remains unconfirmed", ["10109"] * 40)

    def test_10110_requires_valid_10109_as_latest_and_both_numbers_explicitly_empty(self):
        args = ["preflight-internal", "10110"]
        previous = response(build("10109", "VALID"))
        queries = ["latest", "10106", "10110"]
        self.invoke(args, [previous, EMPTY, EMPTY], 0, "no 10110 is visible", queries)
        for entry in (PREVIOUS, EMPTY, response(build("10105", "VALID")), response(build("10106", "VALID")),
                      response({}), response(build("10109", "PROCESSING")), response(build("10109", "FAILED")),
                      response(build("10109", "INVALID")), response(build("10110", "VALID")),
                      response(build("10109", "VALID"), build("10109", "VALID"))):
            with self.subTest(entry=entry):
                self.invoke(args, [entry], 1, "Expected 10109", ["latest"])
        for index, number in enumerate(("10106", "10110"), start=1):
            prefix = [previous] + [EMPTY] * (index - 1)
            for state in ("PROCESSING", "VALID", "INVALID", "FAILED"):
                with self.subTest(number=number, state=state):
                    self.invoke(args, prefix + [response(build(number, state))],
                                1, "already present", queries[:index + 1])
        for error in BAD:
            for index in range(len(queries)):
                with self.subTest(error=error, index=index):
                    replies = [previous, EMPTY][:index] + [error]
                    self.invoke(args, replies, 1, "Cannot verify", queries[:index + 1])

    def test_10110_wait_needs_one_matching_valid_ios_build(self):
        args = ["wait", "10110", "1.0"]
        current = build("10110", "VALID")
        self.invoke(args, [EMPTY, response(build("10110", "PROCESSING")), response(current)],
                    0, "state=VALID", ["10110"] * 3)
        for reply in (response(build("10109", "VALID")), response(current, current)):
            self.invoke(args, [reply], 1, "Unconfirmed internal build number", ["10110"])
        for state in ("FAILED", "INVALID"):
            self.invoke(args, [response(build("10110", state))], 1, "is " + state, ["10110"])
        for reply in (EMPTY, response(build("10110", "PROCESSING")), [503, "{}"]):
            with self.subTest(reply=reply):
                self.invoke(args, [reply], 1, "remains unconfirmed", ["10110"] * 40)

    def test_wait_must_confirm_valid(self):
        args = ["wait", "10105", "1.0"]
        self.invoke(args, [EMPTY, response(build("10105", "PROCESSING")), response(build("10105", "VALID"))],
                    0, "state=VALID", ["10105"] * 3)
        self.invoke(args, [response(build("10104", "VALID"))], 1, "Unconfirmed internal build number", ["10105"])
        for state in ("FAILED", "INVALID"):
            with self.subTest(state=state):
                self.invoke(args, [response(build("10105", state))], 1, "is " + state, ["10105"])
        for reply in (EMPTY, response(build("10105", "PROCESSING")), [503, "{}"]):
            with self.subTest(reply=reply):
                self.invoke(args, [reply], 1, "remains unconfirmed", ["10105"] * 40)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--require-ruby", action="store_true")
    options, other = parser.parse_known_args()
    SOURCE = options.source
    if options.require_ruby and not RUBY:
        parser.error("--require-ruby needs a local Ruby executable")
    unittest.main(argv=[__file__, *other])
