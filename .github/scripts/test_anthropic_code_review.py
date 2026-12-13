"""Regression tests for the authenticated request used by the manual review."""

import contextlib
import io
import json
import os
import unittest
from unittest.mock import patch

import anthropic_code_review as review


class ReviewRequestTests(unittest.TestCase):
    @patch.dict(os.environ, {"ANTHROPIC_API_KEY": "test-placeholder"})
    @patch.object(review, "HTTPSConnection")
    def test_redirect_is_an_error_after_one_request(self, connection):
        for status in (301, 302, 303, 307, 308):
            with self.subTest(status=status):
                connection.reset_mock()
                server = connection.return_value
                server.getresponse.return_value.status = status
                with self.assertRaisesRegex(ValueError, str(status)):
                    review.review(b"{}")
                connection.assert_called_once_with("api.anthropic.com", timeout=100)
                server.request.assert_called_once()
                self.assertEqual(server.request.call_args.args, ("POST", "/v1/messages"))
                server.close.assert_called_once()

    @patch.dict(os.environ, {"ANTHROPIC_API_KEY": "test-placeholder"})
    @patch.object(review, "HTTPSConnection")
    def test_text_round_trips_as_one_log_line(self, connection):
        note = "first\n::warning::second ##[warning]"
        body = {"model": review.MODEL, "usage": {"input_tokens": 9, "output_tokens": 8},
                "stop_reason": "end_turn", "content": [{"type": "text", "text": note}]}
        reply = io.BytesIO(json.dumps(body).encode())
        reply.status = 200
        connection.return_value.getresponse.return_value = reply
        with contextlib.redirect_stdout(io.StringIO()) as output:
            review.review(b"{}")
        metrics, line = output.getvalue().splitlines()
        self.assertIn("input_tokens=9 output_tokens=8", metrics)
        self.assertNotIn("::", line)
        self.assertNotIn("##[", line)
        self.assertEqual(json.loads(line.removeprefix("review_json=")), note)


class InputCredentialGuardTests(unittest.TestCase):
    REVISION = "f" * 40
    EXCERPT = "EchoelStudio/App/Body/PhoneMotionSource.swift:1-1"

    @patch.object(review.urllib.request, "urlopen")
    def test_accidental_credentials_in_historical_public_source_are_refused(self, fetch):
        body = fetch.return_value.__enter__.return_value
        samples = ("sk-" + "ant-" + "A" * 32,
                   "gh" + "p_" + "Z" * 32,
                   "-----BEGIN " + "PRIVATE KEY-----")
        for sample in samples:
            with self.subTest(kind=sample[:2]):
                fetch.reset_mock()
                body.read.return_value = f'let value = "{sample}"\n'.encode("utf-8")
                with patch.dict(os.environ, {"REVIEW_REVISION": self.REVISION,
                                             "REVIEW_EXCERPTS": self.EXCERPT,
                                             "REVIEW_FOCUS": "Inspect the public source"}):
                    with self.assertRaisesRegex(ValueError, "possible credential"):
                        review.prepare()
                fetch.assert_called_once()

    @patch.object(review.urllib.request, "urlopen")
    def test_accidental_credential_in_operator_question_blocks_network_fetch(self, fetch):
        with patch.dict(os.environ, {"REVIEW_REVISION": self.REVISION,
                                     "REVIEW_EXCERPTS": self.EXCERPT,
                                     "REVIEW_FOCUS": "Check " + "gh" + "p_" + "Z" * 32}):
            with self.assertRaisesRegex(ValueError, "possible credential"):
                review.prepare()
        fetch.assert_not_called()

    @patch.object(review.urllib.request, "urlopen")
    def test_public_excerpt_without_credential_is_permitted(self, fetch):
        fetch.return_value.__enter__.return_value.read.return_value = b"let value = 42\n"
        with patch.dict(os.environ, {"REVIEW_REVISION": self.REVISION,
                                     "REVIEW_EXCERPTS": self.EXCERPT,
                                     "REVIEW_FOCUS": "Inspect"}):
            message = review.prepare()
        self.assertIn("1: let value = 42", message["messages"][0]["content"])
        self.assertEqual(message["model"], review.MODEL)
        fetch.assert_called_once()
