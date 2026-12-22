import unittest
import uuid

from watch_receipt import companion_seen, fresh_link, registration_stalled, verify, warming_sample


class WatchReceiptTests(unittest.TestCase):
    def setUp(self):
        self.run, self.play, self.stop = [str(uuid.uuid4()).upper() for _ in range(3)]
        self.phone = dict(runID=self.run, sessionActivated=True, isPaired=True,
                          messages=[f"received play {self.play}", f"play {self.play} ready age=0.1",
                                    f"status {uuid.uuid4()} ready age=0.1 confirmed={self.play}",
                                    f"stop {self.stop} ready age=0.2"])
        self.watch = dict(runID=self.run, stage="completed", passed=True,
                          play=dict(id=self.play, playing=True), stop=dict(id=self.stop, playing=False))

    def test_a_paired_snapshot_before_reboot_is_not_current(self):
        state = dict(self.phone, sample=7, watchAppInstalled=False)
        self.assertTrue(fresh_link(state, self.run, "isPaired"))
        self.assertFalse(fresh_link(state, self.run, "watchAppInstalled"))
        self.assertFalse(fresh_link(state, self.run, "isPaired", 7))
        self.assertTrue(fresh_link(dict(state, sample=8), self.run, "isPaired", 7))
        for changed in [dict(runID=self.stop), dict(sessionActivated=False), dict(isPaired=False),
                        dict(sample=True), dict(sample=0), dict(sample="8")]:
            self.assertFalse(fresh_link(dict(state, **changed), self.run, "isPaired"))
        self.assertFalse(fresh_link(self.phone, self.run, "isPaired"))

    def test_paired_but_one_sided_phone_needs_registration(self):
        state = dict(self.phone, sample=386, watchAppInstalled=False, sessionReachable=False, messages=[])
        self.assertTrue(fresh_link(state, self.run, "isPaired", 147))
        self.assertFalse(companion_seen(state, self.run, 147))
        for key in ("watchAppInstalled", "sessionReachable"):
            self.assertFalse(companion_seen(dict(state, **{key: "true"}), self.run, 147))
            active = dict(state, **{key: True})
            self.assertTrue(companion_seen(active, self.run, 147))
            self.assertFalse(companion_seen(active, self.run, 386))
            self.assertFalse(companion_seen(active, self.stop, 147))
            self.assertFalse(companion_seen(dict(active, sessionActivated=False), self.run, 147))
            self.assertFalse(companion_seen(dict(active, isPaired=False), self.run, 147))
            with self.assertRaises(ValueError):
                verify(self.watch, active, self.run)

    def test_a_real_exchange_can_outpace_the_installation_flag(self):
        verify(self.watch, dict(self.phone, watchAppInstalled=False, sessionReachable=False), self.run)
        for stage in ("launch", "handshakeFailed", "replyFailed"):
            with self.assertRaises(ValueError):
                verify(dict(self.watch, stage=stage), self.phone, self.run)

    def test_only_a_fresh_silent_pair_can_restart_before_transport(self):
        state = dict(self.phone, sample=16, watchAppInstalled=False, sessionReachable=False, messages=[])
        self.assertTrue(registration_stalled(state, self.run, 1))
        self.assertFalse(registration_stalled(state, self.run, 16))
        self.assertFalse(registration_stalled(state, self.stop, 1))
        for key in ("watchAppInstalled", "sessionReachable", "messages"):
            self.assertFalse(registration_stalled({k: v for k, v in state.items() if k != key}, self.run, 1))
        for changed in [dict(sessionActivated=False), dict(isPaired=False), dict(sample=True),
                        dict(watchAppInstalled=True), dict(sessionReachable=True),
                        dict(watchAppInstalled=0), dict(sessionReachable="false"),
                        dict(messages=["received status"]), dict(messages=self.phone["messages"])]:
            self.assertFalse(registration_stalled(dict(state, **changed), self.run, 1))

    def test_extension_needs_a_live_pair_and_is_not_a_command_receipt(self):
        state = dict(self.phone, sample=294, watchAppInstalled=False, sessionReachable=False, messages=[])
        self.assertEqual(warming_sample(state, self.run, 270), 294)
        self.assertIsNone(warming_sample(state, self.run, 294))
        self.assertIsNone(warming_sample(state, self.stop, 270))
        for changed in [dict(sessionActivated=False), dict(isPaired=False), dict(sample=True),
                        dict(messages=None), dict(messages=[False]), dict(messages=["undecodable"]),
                        dict(messages=[f"received play {self.play}"]), dict(messages=self.phone["messages"])]:
            self.assertIsNone(warming_sample(dict(state, **changed), self.run, 270))
        state.update(sample=295, messages=[f"status {self.play} refresh age=102"])
        self.assertEqual(warming_sample(state, self.run, 294), 295)
        with self.assertRaises(ValueError):
            verify(self.watch, state, self.run)

    def test_no_status_reply_is_distinct_from_failed_transport(self):
        watch = dict(self.watch, stage="handshakeFailed", passed=False)
        with self.assertRaisesRegex(ValueError, "handshake.*no messages"):
            verify(watch, dict(self.phone, messages=[]), self.run)
        with self.assertRaisesRegex(ValueError, "handshake.*received"):
            verify(watch, dict(self.phone, messages=["received status"]), self.run)

    def test_expired_status_batch_never_confirms_transport(self):
        expired = [f"status {uuid.uuid4()} refresh age={age}" for age in (102, 84, 66, 48, 30, 12)]
        waiting = dict(self.watch, stage="handshakeFailed", passed=False, delayedStartup=True)
        with self.assertRaisesRegex(ValueError, "only expired status requests, count=6"):
            verify(waiting, dict(self.phone, messages=expired), self.run)
        with self.assertRaises(ValueError):
            verify(self.watch, dict(self.phone, messages=expired), self.run)
        for age in ("0.1", "unknown"):
            with self.assertRaisesRegex(ValueError, "iPhone received messages"):
                verify(waiting, dict(self.phone, messages=[f"status {uuid.uuid4()} refresh age={age}"]), self.run)
        verify(self.watch, dict(self.phone, messages=expired + self.phone["messages"]), self.run)

    def test_receipt_recovery_poll(self):
        verify(self.watch, self.phone, self.run)

    def test_no_one_sided_stale_or_reversed_receipts(self):
        data = self.phone["messages"]
        for messages in [[], data[:-1], data[::-1], data + data, [data[1].replace("ready", "busy"), data[-1]]]:
            with self.assertRaises(ValueError):
                verify(self.watch, dict(self.phone, messages=messages), self.run)
        for key, value in [("runID", str(uuid.uuid4())), ("isPaired", False), ("sessionActivated", False)]:
            with self.assertRaises(ValueError):
                verify(self.watch, dict(self.phone, **{key: value}), self.run)

    def test_wrong_command_or_state(self):
        for stop in [dict(id=self.play, playing=False), dict(id=self.stop, playing=True),
                     dict(id=str(uuid.uuid4()), playing=False)]:
            with self.assertRaises(ValueError):
                verify(dict(self.watch, stop=stop), self.phone, self.run)


if __name__ == "__main__":
    unittest.main()
