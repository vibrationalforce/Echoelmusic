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
