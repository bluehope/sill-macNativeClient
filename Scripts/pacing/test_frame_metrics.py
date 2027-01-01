"""Deterministic checks for the optional pacing device summary."""
import unittest

from frame_metrics import FrameMetrics

MS = 1_000_000


class FrameMetricsTest(unittest.TestCase):
    def test_no_frames(self):
        report = FrameMetrics(0).report(2_000 * MS)
        self.assertEqual(report["receive_fps"], 0)
        self.assertEqual(report["payload_mbps"], 0)
        for key in ("first_frame_ms", "first_key_ms", "gap_p95_ms", "age_p95_ms",
                    "gap_max_ms", "fresh_gap_max_ms", "tail_ms", "fresh_tail_ms"):
            self.assertIsNone(report[key])

    def test_startup_and_tail_are_not_interframe_gaps(self):
        sample = FrameMetrics(2_000 * MS)
        sample.frame(2_200 * MS, 5, 10, False)
        report = sample.report(3_000 * MS)
        self.assertEqual(report["first_frame_ms"], 200)
        self.assertIsNone(report["first_key_ms"])
        self.assertIsNone(report["gap_max_ms"])
        self.assertEqual(report["tail_ms"], 800)

    def test_throughput_denominator_and_keyframes(self):
        sample = FrameMetrics(0)
        for i in range(4):
            sample.frame((i + 1) * 100 * MS, 3, 125_000, i % 2)
        row = sample.report(2_000 * MS)
        self.assertEqual((row["receive_fps"], row["payload_mbps"]), (2, 2))
        self.assertEqual((row["keyframes"], row["first_key_ms"]), (2, 200))

    def test_age_and_gap_boundaries(self):
        sample = FrameMetrics(0)
        for ms, age in [(10, 100), (110, 101), (211, 100)]:
            sample.frame(ms * MS, age, 1, False)
        row = sample.report(220 * MS)
        self.assertEqual(row["gaps_over_100ms"], 1)
        self.assertEqual(row["gap_max_ms"], 101)
        self.assertEqual(row["fresh_gap_max_ms"], 201)

    def test_old_frames_hide_a_stall_at_the_same_fps(self):
        rows = []
        for stalled in (False, True):
            sample = FrameMetrics(0)
            for i in range(50):
                sample.frame(i * 20 * MS, 300 if stalled and 10 <= i < 30 else 15, 1, False)
            rows.append(sample.report(1_000 * MS))
        for key in ("receive_fps", "payload_mbps", "gap_max_ms"):
            self.assertEqual(rows[0][key], rows[1][key])
        self.assertEqual([row["fresh_gap_max_ms"] for row in rows], [20, 420])

    def test_unfinished_stall(self):
        sample = FrameMetrics(0)
        sample.frame(10 * MS, 7, 1, True)
        sample.frame(990 * MS, 800, 1, False)
        row = sample.report(1_000 * MS)
        self.assertIsNone(row["fresh_gap_max_ms"])
        self.assertEqual(row["fresh_tail_ms"], 990)
        self.assertEqual(row["tail_ms"], 10)

    def test_invalid_ages_still_count_bytes(self):
        sample = FrameMetrics(0)
        for i, age in enumerate((-1, float("nan"), float("inf"))):
            sample.frame(i * MS, age, 5, False)
        row = sample.report(10 * MS)
        self.assertEqual((row["invalid_ages"], row["frames"], row["payload_bytes"]), (3, 3, 15))
        self.assertIsNone(row["age_p95_ms"])
        self.assertIsNone(row["fresh_tail_ms"])

    def test_nearest_rank_and_coalesced_arrivals(self):
        sample = FrameMetrics(0)
        for age in range(1, 21):
            sample.frame(MS, age, 1, False)
        row = sample.report(5 * MS)
        self.assertEqual((row["age_p95_ms"], row["age_max_ms"]), (19, 20))
        self.assertEqual((row["gap_p95_ms"], row["fresh_gap_max_ms"]), (0, 0))

    def test_independent_ranks(self):
        sample = FrameMetrics(0)
        t = 0
        sample.frame(0, -1, 1, False)
        for n in range(100, 0, -1):
            t += n * MS
            sample.frame(t, 2 * n, 1, False)
        row = sample.report(t)
        for rank in (50, 95, 99):
            self.assertEqual(row[f"age_p{rank}_ms"], 2 * rank)
            self.assertEqual(row[f"gap_p{rank}_ms"], rank)
        self.assertEqual(row["invalid_ages"], 1)

    def test_reconnect_is_a_new_session(self):
        for start in (0, 5_000 * MS):
            sample = FrameMetrics(start)
            sample.frame(start + MS, 1, 1, True)
            row = sample.report(start + 3 * MS)
            self.assertEqual(row["first_key_ms"], 1)
            self.assertIsNone(row["gap_max_ms"])


if __name__ == "__main__":
    unittest.main()
