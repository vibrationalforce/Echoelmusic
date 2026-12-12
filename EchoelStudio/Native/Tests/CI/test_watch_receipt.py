import unittest
import uuid

from watch_receipt import fresh_link, verify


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
