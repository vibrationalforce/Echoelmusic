"""Offline GitHub Contents CAS and Anthropic transport tests; no credentials required."""

import base64
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
import hashlib
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import json
from threading import Barrier, Lock, Thread
import unittest
from unittest.mock import patch

import anthropic_code_review as review
import fable_budget as budget


A, B = "vibrationalforce/echoelmusic", "vibrationalforce/second"


def spec(repo=A, question="How does the loop end?"):
    return review.task_spec(repo, "a" * 40, "Sources/Loop.swift:1-4", question)


def initial():
    return dict(campaign=budget.CAMPAIGN, opening=0, enabled=True, repositories=[A, B], tasks={})


def blob(data):
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()


class Store:
    def __init__(self):
        self.state = initial()

    def read(self):
        return blob(budget.dump(self.state)), deepcopy(self.state)

    def write(self, version, state):
        if version != self.read()[0]:
            raise budget.Conflict
        self.state = deepcopy(state)


def packet():
    return budget.dump(dict(model=review.MODEL, system=review.SYSTEM,
                            max_tokens=budget.MAX_OUTPUT, output_config={"effort": "medium"},
                            messages=[{"role": "user", "content": "public excerpt"}]))


def reply():
    return {"model": review.MODEL, "usage": {"input_tokens": 11, "output_tokens": 7},
            "content": [{"type": "text", "text": "OK"}], "stop_reason": "end_turn"}


class BudgetTests(unittest.TestCase):
    def setUp(self):
        self.store = Store()
        self.key = budget.enqueue(self.store, spec(), "regression", 800)
        self.enterContext(patch.dict("os.environ", {"ANTHROPIC_API_KEY": "offline"}))

    def test_status_is_read_only(self):
        with patch.object(self.store, "write") as write, patch.object(review, "request_json") as api:
            with patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertIsNone(review.prepare_job(self.store, "status"))
            self.assertIn("available_micro_usd=100000000", out.getvalue())
            write.assert_not_called()
            api.assert_not_called()

    def test_missing_ledger_and_unconfirmed_receipt_never_send(self):
        remote = budget.GitHubLedger("offline")
        with patch.object(remote, "request", side_effect=ValueError("HTTP 404")), patch.object(
                review, "request_json") as api:
            with self.assertRaisesRegex(ValueError, "404"):
                review.review(packet(), remote, self.key, "1")
            api.assert_not_called()
        with patch.object(remote, "read", side_effect=self.store.read), patch.object(
                remote, "request", return_value={"content": {"sha": "0"*40}}), patch.object(
                review, "request_json") as api:
            with self.assertRaisesRegex(ValueError, "Unconfirmed"):
                review.review(packet(), remote, self.key, "1")
            api.assert_not_called()

    def test_repeated_conflicts_stop_before_charge(self):
        with patch.object(self.store, "write", side_effect=budget.Conflict) as write, patch.object(
                review, "request_json") as api:
            with self.assertRaisesRegex(ValueError, "busy"):
                review.review(packet(), self.store, self.key, "1")
            self.assertEqual(write.call_count, 5)
            api.assert_not_called()

    def test_exact_budget_boundary_and_one_microdollar_short(self):
        self.store.state["opening"] = budget.LIMIT - budget.HOLD + 1
        with patch.object(review, "request_json") as transport:
            with self.assertRaisesRegex(ValueError, "Insufficient"):
                review.review(packet(), self.store, self.key, "1")
            transport.assert_not_called()
        self.store.state["opening"] -= 1
        budget.reserve(self.store, self.key, "1")
        self.assertEqual(budget.validate(self.store.state), budget.LIMIT)
        budget.settle(self.store, self.key, "1", 368)
        self.assertEqual(budget.validate(self.store.state), budget.LIMIT - budget.HOLD + 368)

    def test_priorities_context_size_and_dedup_across_repositories(self):
        other = budget.enqueue(self.store, spec(B), "regression", 500)
        high = budget.enqueue(self.store, spec(B, "What blocks release?"), "blocker", 1500)
        self.assertEqual(budget.next_task(self.store.state), high)
        with self.assertRaisesRegex(ValueError, "Higher-ranked"):
            budget.reserve(self.store, self.key, "1")
        budget.reserve(self.store, high, "2")
        budget.settle(self.store, high, "2", 240)
        self.assertEqual(budget.next_task(self.store.state), other)
        self.assertEqual(budget.enqueue(self.store, spec(), "blocker", 2), self.key)
        self.assertEqual(len(self.store.state["tasks"]), 3)

    def test_scope_and_campaign_identity_fail_closed(self):
        with self.assertRaisesRegex(ValueError, "outside"):
            budget.enqueue(self.store, spec("vibrationalforce/unlisted"), "blocker", 2)
        for field, value in (("campaign", "new"), ("opening", -1), ("opening", True),
                             ("enabled", "true"), ("repositories", [A] * 16),
                             ("tasks", [])):
            with self.subTest(field=field), self.assertRaises(ValueError):
                budget.validate(dict(self.store.state, **{field: value}))
        self.store.state["enabled"] = False
        with patch.object(review, "request_json") as transport:
            with self.assertRaisesRegex(ValueError, "disabled"):
                review.review(packet(), self.store, self.key, "1")
            transport.assert_not_called()

    def test_ambiguous_messages_timeout_keeps_hold_across_fresh_runner(self):
        with patch.object(review, "request_json", side_effect=[{"input_tokens": 9}, TimeoutError()]):
            with self.assertRaises(TimeoutError):
                review.review(packet(), self.store, self.key, "1")
        fresh = Store()
        fresh.state = json.loads(budget.dump(self.store.state))
        other = budget.enqueue(fresh, spec(B), "blocker", 100)
        with patch.object(review, "request_json") as transport:
            for key, run in ((self.key, "1"), (self.key, "2"), (other, "3")):
                with self.assertRaises(ValueError):
                    review.review(packet(), fresh, key, run)
            transport.assert_not_called()
        self.assertEqual(budget.validate(fresh.state), budget.HOLD)

    def test_lost_write_ack_does_not_authorize_send(self):
        write = self.store.write

        def lost(*args):
            write(*args)
            raise TimeoutError

        with patch.object(self.store, "write", side_effect=lost), patch.object(review, "request_json") as api:
            with self.assertRaises(TimeoutError):
                review.review(packet(), self.store, self.key, "1")
            api.assert_not_called()
        self.assertEqual(self.store.state["tasks"][self.key]["status"], "held")

    def test_lost_settlement_never_retries_messages(self):
        write = self.store.write

        def no_settle(version, state):
            if state["tasks"][self.key]["status"] == "settled":
                raise OSError("no receipt")
            write(version, state)

        with patch.object(self.store, "write", side_effect=no_settle), patch.object(
                review, "request_json", side_effect=[{"input_tokens": 8}, reply()]) as api:
            with self.assertRaises(OSError):
                review.review(packet(), self.store, self.key, "17")
            self.assertEqual(api.call_count, 2)
            with self.assertRaisesRegex(ValueError, "claimed"):
                review.review(packet(), self.store, self.key, "18")
            self.assertEqual(api.call_count, 2)
        self.assertEqual(budget.validate(self.store.state), budget.HOLD)

    def test_usage_may_exceed_count_and_rerun_cannot_take_next(self):
        body = reply()
        body["usage"]["input_tokens"] = review.MAX_INPUT_TOKENS + 100
        body["stop_reason"] = "max_tokens"
        with patch.object(review, "request_json", side_effect=[{"input_tokens": 4}, body]):
            with self.assertRaisesRegex(ValueError, "did not finish"):
                review.review(packet(), self.store, self.key, "9")
        self.assertEqual(budget.validate(self.store.state), 20100 * 8 + 7 * 40)
        other = budget.enqueue(self.store, spec(B), "regression", 80)
        with self.assertRaisesRegex(ValueError, "workflow run"):
            budget.reserve(self.store, other, "9")

    def test_unpriced_or_malformed_usage_preserves_hold(self):
        for delta in ({"input_tokens": True}, {"output_tokens": -1}, {"cache_read_input_tokens": 4},
                      {"server_tool_use": {"web_search_requests": 1}}, {"service_tier": "priority"},
                      {"speed": "fast"}, {"inference_geo": "us"}, {"future_cost": 7}):
            with self.subTest(delta=delta):
                db = Store()
                key = budget.enqueue(db, spec(), "blocker", 100)
                body = reply()
                body["usage"].update(delta)
                with patch.object(review, "request_json", side_effect=[{"input_tokens": 5}, body]):
                    with self.assertRaises(ValueError):
                        review.review(packet(), db, key, "5")
                self.assertEqual(budget.validate(db.state), budget.HOLD)

    def test_invalid_count_accounts_zero_and_unblocks_queue(self):
        with patch.object(review, "request_json", return_value={"input_tokens": 20001}) as api:
            with self.assertRaisesRegex(ValueError, "token estimate"):
                review.review(packet(), self.store, self.key, "1")
            api.assert_called_once()
        self.assertEqual(self.store.state["tasks"][self.key]["status"], "skipped")
        self.assertEqual(budget.validate(self.store.state), 0)

    def test_reordered_ranges_same_task_and_overlaps_rejected(self):
        args = (A, "a" * 40)
        a, b = "Sources/Core/A.swift:1-4", "Tests/B.swift:1-7"
        self.assertEqual(review.task_spec(*args, f"{a},{b}", "review"),
                         review.task_spec(*args, f" {b}, {a} ", "review"))
        with self.assertRaisesRegex(ValueError, "Overlapping"):
            review.task_spec(*args, f"{a},{a}", "review")

    def test_prepare_enqueue_and_next_use_only_public_pinned_source(self):
        env = dict(REVIEW_REPOSITORY=B, REVIEW_REVISION="a"*40, REVIEW_EXCERPTS="Sources/B.swift:1-2",
                   REVIEW_FOCUS="What fails?", REVIEW_PRIORITY="blocker")
        with patch.dict("os.environ", env), patch.object(review.urllib.request, "urlopen",
                side_effect=lambda *a, **k: io.BytesIO(b"first\nsecond\n")) as public, patch.object(
                review, "request_json") as api:
            submitted = review.prepare_job(self.store, "enqueue")
            self.assertEqual(review.prepare_job(self.store, "next"), submitted)
            public.assert_called_with(f"{review.RAW}/{B}/{'a'*40}/Sources/B.swift", timeout=15)
            api.assert_not_called()


class ContentsRaceTests(unittest.TestCase):
    def test_two_independent_runners_race_for_last_reservation(self):
        # A local Contents API double enforces the real adapter's path, SHA precondition,
        # status codes and returned blob. The barrier forces both reads of the same version.
        db = Store()
        key = budget.enqueue(db, spec(A), "blocker", 100)
        budget.enqueue(db, spec(B), "regression", 100)
        db.state["opening"] = budget.LIMIT - budget.HOLD
        barrier, lock = Barrier(2, timeout=5), Lock()
        reads, statuses = [], []
        data = budget.dump(db.state)

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def answer(self, status, body):
                self.send_response(status)
                self.end_headers()
                self.wfile.write(budget.dump(body))

            def do_GET(self):
                if self.path != budget.PATH + "?ref=budget%2Fuvf-2026-12-10":
                    return self.answer(404, {})
                with lock:
                    snapshot = data
                    reads.append(None)
                    first = len(reads) <= 2
                if first:
                    barrier.wait()
                self.answer(200, dict(type="file", encoding="base64", sha=blob(snapshot),
                                      content=base64.b64encode(snapshot).decode()))

            def do_PUT(self):
                nonlocal data
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if self.path != budget.PATH or body["branch"] != budget.BRANCH:
                    return self.answer(404, {})
                with lock:
                    if body["sha"] != blob(data):
                        statuses.append(409)
                        return self.answer(409, {})
                    data = base64.b64decode(body["content"], validate=True)
                    statuses.append(200)
                    self.answer(200, {"content": {"sha": blob(data)}})

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                def connection(host, timeout):
                    self.assertEqual(host, "api.github.com")
                    return HTTPConnection(*server.server_address, timeout=timeout)

                def runner(run):
                    try:
                        budget.reserve(budget.GitHubLedger("offline"), key, run)
                        return True
                    except ValueError as exc:
                        self.assertIn("already claimed", str(exc))
                        return False

                with patch.object(budget, "HTTPSConnection", side_effect=connection), ThreadPoolExecutor(2) as pool:
                    self.assertEqual(sorted(pool.map(runner, ["1", "2"])), [False, True])
                self.assertCountEqual(statuses, [200, 409])
                self.assertEqual(budget.validate(json.loads(data)), budget.LIMIT)
            finally:
                server.shutdown()
                thread.join(5)


if __name__ == "__main__":
    unittest.main()
