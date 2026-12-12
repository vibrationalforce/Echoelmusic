"""Regression tests for the authenticated request used by the manual review."""

import contextlib
import io
import json
import unittest
from unittest.mock import patch

from unittest.mock import Mock

import anthropic_code_review as review


def packet(**changes):
    value = {"model": review.MODEL, "max_tokens": review.MAX_OUTPUT_TOKENS,
             "system": review.SYSTEM, "output_config": {"effort": "medium"},
             "messages": [{"role": "user", "content": "public Swift excerpt"}]}
    value.update(changes)
    return json.dumps(value).encode()


class ReviewRequestTests(unittest.TestCase):
    def setUp(self):
        self.ledger = Mock()
        self.reserve = self.enterContext(patch.object(review.budget, "reserve"))
        self.settle = self.enterContext(patch.object(review.budget, "settle"))

    def send(self, payload):
        return review.review(payload, self.ledger, "task", "7")

    @patch.object(review, "HTTPSConnection")
    def test_redirect_is_an_error_after_one_request(self, connection):
        for status in (301, 302, 303, 307, 308):
            with self.subTest(status=status):
                connection.reset_mock()
                server = connection.return_value
                server.getresponse.return_value.status = status
                with self.assertRaisesRegex(ValueError, str(status)):
                    review.request_json("/v1/messages", b"{}", "test-placeholder", 100)
                connection.assert_called_once_with("api.anthropic.com", timeout=100)
                server.request.assert_called_once()
                self.assertEqual(server.request.call_args.args, ("POST", "/v1/messages"))
                server.close.assert_called_once()

    @patch.dict("os.environ", {"ANTHROPIC_API_KEY": "test-placeholder"})
    @patch.object(review, "request_json")
    def test_text_round_trips_as_one_log_line(self, request):
        note = "first\n::warning::second ##[warning]"
        body = {"model": review.MODEL, "usage": {"input_tokens": 9, "output_tokens": 8},
                "stop_reason": "end_turn", "content": [{"type": "text", "text": note}]}
        request.side_effect = [{"input_tokens": 9}, body]
        with contextlib.redirect_stdout(io.StringIO()) as output:
            self.send(packet())
        estimate, metrics, line = output.getvalue().splitlines()
        self.assertIn("estimated_max_usd=", estimate)
        self.assertIn("input_tokens=9 output_tokens=8", metrics)
        self.assertNotIn("::", line)
        self.assertNotIn("##[", line)
        self.assertEqual(json.loads(line.removeprefix("review_json=")), note)
        self.assertEqual([x.args[0] for x in request.call_args_list],
                         ["/v1/messages/count_tokens", "/v1/messages"])
        sent = json.loads(request.call_args.args[1])
        self.assertEqual(sent["model"], "claude-fable-5-2")
        self.assertEqual(sent["output_config"], {"effort": "medium"})
        self.assertEqual(sent["max_tokens"], 4096)
        self.assertEqual(sent["service_tier"], "standard_only")
        self.assertEqual(sent["inference_geo"], "global")
        self.settle.assert_called_once_with(self.ledger, "task", "7", 392)

    @patch.dict("os.environ", {"ANTHROPIC_API_KEY": "test-placeholder"})
    @patch.object(review, "request_json")
    def test_invalid_or_over_budget_count_blocks_billable_request(self, request):
        for tokens in (None, True, 0, -1, "10", review.MAX_INPUT_TOKENS + 1):
            with self.subTest(tokens=tokens):
                request.reset_mock()
                request.return_value = {"input_tokens": tokens}
                with self.assertRaisesRegex(ValueError, "token estimate"):
                    self.send(packet())
                self.settle.assert_called_with(self.ledger, "task", "7", 0, skipped=True)
                request.assert_called_once()
                self.assertEqual(request.call_args.args[0], "/v1/messages/count_tokens")

    @patch.dict("os.environ", {"ANTHROPIC_API_KEY": "test-placeholder"})
    @patch.object(review, "request_json")
    def test_model_budget_and_tool_overrides_are_rejected(self, request):
        for changes in ({"model": "other"}, {"max_tokens": 4097},
                        {"speed": "fast"}, {"tools": []},
                        {"messages": [{"role": "user", "content": "x" * 32001}]}):
            with self.subTest(changes=list(changes)):
                with self.assertRaises(ValueError):
                    self.send(packet(**changes))
                request.assert_not_called()

    @patch.dict("os.environ", {"ANTHROPIC_API_KEY": ""})
    @patch.object(review, "request_json")
    def test_missing_key_never_calls_api(self, request):
        with self.assertRaisesRegex(ValueError, "Missing"):
            self.send(packet())
        request.assert_not_called()
