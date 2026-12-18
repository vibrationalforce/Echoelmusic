"""Synthetic fan-out diagnostic. Run with Python 3; no network or SDK required.

A fake slow encoder blocks its first append while a second encoder is instant.
The sequential case models the actual order in StreamPublisher.append; the
independent case is an unshipped topology used as a comparison. It does not
measure network, codec, tap acquisition, capture/display or iPhone latency.
"""
from collections import deque
from pathlib import Path
import json
import re
import sys
import unittest


def setting(path, pattern):
    match = re.search(pattern, path.read_text(encoding="utf-8"))
    if not match:
        raise ValueError(f"{path.name} no longer matches the diagnostic model")
    return int(match[1])


def source_settings(studio):
    streaming = studio / "App" / "Streaming"
    publisher = (streaming / "StreamPublisher.swift").read_text(encoding="utf-8")
    if len(re.findall(r"for \(id, destination\) in destinations[^\n]*\n"
                      r"(?:[^\n]*\n){2} *await stream\.append\(", publisher)) != 2:
        raise ValueError("StreamPublisher has changed; verify fan-out before using this model")
    return (
        setting(streaming / "FieldStreamSource.swift", r"\.bufferingNewest\((\d+)\)"),
        setting(streaming / "MasterAudioTap.swift", r"let pending = (\d+)"),
        setting(studio / "Core/Sources/EchoelCore/Streaming.swift", r"let framesPerSecond = (\d+)"),
    )


def route(arrivals, capacity, sinks):
    """Simulate one ordered consumer with a bounded newest-only source queue."""
    pending = deque(maxlen=capacity)
    delivered = {name: [] for name, _ in sinks}
    first = set(delivered)
    available = 0
    dropped = 0

    def drain(until):
        nonlocal available
        while pending:
            start = max(available, pending[0])
            if start > until:
                return
            arrival = pending.popleft()
            available = start
            for name, first_delay in sinks:
                if name in first:
                    available += first_delay
                    first.remove(name)
                delivered[name].append(available - arrival)

    for arrival in arrivals:
        drain(arrival)
        dropped += len(pending) == capacity
        pending.append(arrival)
        drain(arrival)
    drain(float("inf"))
    return delivered, dropped


def summary(ages, dropped):
    ordered = sorted(ages)
    return {
        "delivered": len(ages),
        "dropped_before_dispatch": dropped,
        "max_age_ms": ordered[-1],
        "p95_age_ms": ordered[(95 * len(ages) + 99) // 100 - 1],
    }


def exercise(arrivals, capacity, stall):
    slow, fast = ("slow", stall), ("fast", 0)
    serial_first, early_drop = route(arrivals, capacity, (slow, fast))
    serial_last, late_drop = route(arrivals, capacity, (fast, slow))
    separate_slow, slow_drop = route(arrivals, capacity, (slow,))
    separate_fast, fast_drop = route(arrivals, capacity, (fast,))
    return {
        "synthetic_initial_stall_ms": stall,
        "source_capacity": capacity,
        "serial_fast_branch_slow_destination_first": summary(serial_first["fast"], early_drop),
        "serial_fast_branch_fast_destination_first": summary(serial_last["fast"], late_drop),
        "separate_fast_branch": summary(separate_fast["fast"], fast_drop),
        "separate_slow_branch": summary(separate_slow["slow"], slow_drop),
    }


class FanoutScenario(unittest.TestCase):
    def test_slow_consumer_ages_and_drops_fast_destination_frames_in_both_orders(self):
        results = exercise(tuple(i * 1000 // 30 for i in range(20)), 4, 250)
        slow_first = results["serial_fast_branch_slow_destination_first"]
        fast_first = results["serial_fast_branch_fast_destination_first"]
        self.assertEqual((slow_first["max_age_ms"], slow_first["dropped_before_dispatch"]), (250, 3))
        self.assertGreater(fast_first["max_age_ms"], 0)
        self.assertEqual(fast_first["dropped_before_dispatch"], 3)
        self.assertEqual(results["separate_fast_branch"], summary([0] * 20, 0))

    def test_bounded_queue_drops_only_at_slow_worker_after_isolation(self):
        results = exercise(tuple(range(0, 1700, 100)), 8, 1000)
        self.assertEqual(results["serial_fast_branch_slow_destination_first"]["dropped_before_dispatch"], 1)
        self.assertEqual(results["separate_slow_branch"]["dropped_before_dispatch"], 1)
        self.assertEqual(results["separate_fast_branch"], summary([0] * 17, 0))

    def test_no_stall_does_not_inflate_latency(self):
        results = exercise((0, 33, 66), 4, 0)
        self.assertEqual(results["serial_fast_branch_slow_destination_first"], summary([0] * 3, 0))


if __name__ == "__main__":
    if "--test" in sys.argv:
        unittest.main(argv=[sys.argv[0]])
    else:
        video_capacity, audio_capacity, fps = source_settings(Path(__file__).resolve().parents[2])
        print(json.dumps({
            "note": "Synthetic app queue age only. No device, network or audio/video latency measured.",
            "video": exercise(tuple(i * 1000 // fps for i in range(20)), video_capacity, 250),
            "audio_with_synthetic_100ms_blocks": exercise(tuple(range(0, 1700, 100)), audio_capacity, 1000),
        }, indent=2))

