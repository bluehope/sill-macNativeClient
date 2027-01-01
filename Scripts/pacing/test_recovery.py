"""Only strings. No relay, device or host process."""
import unittest

from recovery import recipe, report


def log(ages, seen=5):
    lines = [f"12:00:{t:02}.123 dev:  40 fps  age {a}/80  rtt 15/18  in 740 kB  keys {int(t == 1)}  newest {100 + int(t >= seen)}.000"
             for t, a in enumerate(ages, 1)]
    return "\n".join(lines + ["12:00:12.123 dev: closed (done)"])


BASE = "12:00:00.000 relay: downlink 25 Mbit/s"
ONE = BASE + "\n12:00:03.000 relay: downlink 1 Mbit/s\n12:00:03.800 relay: downlink 25 Mbit/s"
TWO = ONE + "\n12:00:06.000 relay: downlink 1 Mbit/s\n12:00:06.800 relay: downlink 25 Mbit/s"
QUIET = "2026-01-01 12:00:03.500 Still: for 6 s after the frame of 101.000"


class RecoveryTests(unittest.TestCase):
    def test_matched_link(self):
        self.assertNotIn("--rate-at", recipe("control"))
        self.assertIn("3:1,3.75:25,6:1,6.75:25", recipe("repeated"))
        self.assertIn("--still-at 3.5:6", recipe("quiet"))
        self.assertIsNone(report("control", log([20]*12), BASE, "")["recovery_max_ms"])

    def test_whole_window_including_boundary(self):
        r = report("single", log([20]*4 + [45]*8), ONE, "")
        self.assertEqual(r["recovery_ms"], [1323])
        self.assertEqual(r["keyframes"], 1)

    def test_dont_pool_recoveries(self):
        r = report("repeated", log([46]*5 + [20]*7), TWO, "")
        self.assertEqual(r["recovery_ms"], [None, 1323])
        self.assertEqual(r["unobserved"], 1)
        self.assertIsNone(r["recovery_max_ms"])

    def test_midnight(self):
        dev = log([40]*12).replace("12:00", "00:00")
        rates = ONE.replace("12:00:00", "23:59:59").replace("12:00", "00:00")
        self.assertEqual(report("single", dev, rates, "")["recovery_ms"], [1323])

    def test_still_seen_or_late(self):
        for seen, wait in [(5, 1623), (10, None)]:
            r = report("quiet", log([50]*12, seen), ONE, QUIET)
            self.assertEqual(r["final_seen"], int(wait is not None))
            self.assertEqual(r["final_observation_ms"], wait)

    def test_reject_missing_data(self):
        dev = log([30]*12)
        for device, relay, host in [(dev, ONE, ""), (dev, BASE, QUIET), (log([30]*8), ONE, QUIET),
                                    (dev.replace("done", "error"), ONE, QUIET),
                                    (dev.replace("newest", "other"), ONE, QUIET)]:
            with self.assertRaises(ValueError):
                report("quiet", device, relay, host)


if __name__ == "__main__":
    unittest.main()
