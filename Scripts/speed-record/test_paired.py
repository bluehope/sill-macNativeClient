"""Known-answer comparisons of small, invented rows."""
import unittest

from paired import compare


def row(rev, pair, gap, fmt="420-8"):
    return dict(revision=rev, pair=str(pair), scenario="scroll", stage="arrival", state="ok",
                conditions=dict(environment="example", geometry="5120x2880", format=fmt, path="loopback",
                                workload="scroll-v1", protocol="arrival-v1"),
                data=dict(gap_max_ms=gap, closed="done", invalid_ages=0))


def table(rows):
    return list(compare(rows, "a", "b"))


class PairedTests(unittest.TestCase):
    def test_paired_not_difference_of_medians(self):
        rows = [row(rev, i, x) for rev, xs in [("a", [50, 20, 5]), ("b", [30, 19, 7])]
                for i, x in enumerate(xs)]
        r, = table(rows)
        self.assertEqual((r["delta"], r["direction"], r["matched"]), (-1, "mixed", 3))

    def test_equal_and_both_directions(self):
        for x, expected in [(0, "favorable"), (1, "unchanged"), (2, "unfavorable")]:
            r, = table([row("a", 1, 1), row("b", 1, x)])
            self.assertEqual(r["direction"], expected)

    def test_format_separation(self):
        rows = [row("a", 1, 2), row("b", 1, 3), row("a", 1, 10, "444-8"), row("b", 1, 5, "444-8")]
        self.assertEqual({r["conditions"]["format"]: r["delta"] for r in table(rows)},
                         {"420-8": 1, "444-8": -5})
        self.assertTrue(all(r["direction"] == "unknown" for r in table([rows[0], rows[3]])))

    def test_missing_and_incomplete(self):
        for bad in [dict(invalid_ages=1), dict(closed="error"), dict(gap_max_ms=None)]:
            b = row("b", 1, 2)
            b["data"].update(bad)
            r, = table([row("a", 1, 0), b, row("b", 2, 1)])
            self.assertEqual((r["delta"], r["missing"]), (None, 2))

    def test_alignment_and_geometry(self):
        a, b = row("a", 1, 1), row("b", 1, 2)
        for r in (a, b):
            r.update(stage="picture", data=dict(width=10, height=10, alignment="center", block_ssim=.7))
        b["data"]["alignment"] = "shifted"
        self.assertIsNone(table([a, b])[0]["delta"])
        b["data"].update(alignment="center", width=12)
        self.assertEqual([r["matched"] for r in table([a, b])], [0, 0])

    def test_no_selection_or_silent_overwrite(self):
        a, b = row("a", 1, 1), row("b", 1, 2)
        for rows in [[a, a, b], [a], [a, row("b", 1, float("inf"))], [a, row("c", 1, 2)],
                     [a, dict(b, conditions={})], [a, dict(b, data=dict(bogus=7))]]:
            with self.assertRaises(ValueError):
                table(rows)
        with self.assertRaises(ValueError):
            list(compare([a, b], "a", "a"))

    def test_interrupted_observer(self):
        samples = [dict(row(rev, 1, 0), stage="display", data=dict(gap500=2, polls_lost=n))
                   for rev, n in [("a", 1), ("b", 0)]]
        r, = table(samples)
        self.assertEqual((r["matched"], r["delta"]), (0, None))

    def test_traffic_is_context(self):
        rows = [dict(row(rev, 1, 0), stage="desktop",
                     data=dict(width=16, height=16, ticks=32, softwareHEVCBytes=count))
                for rev, count in [("a", 0), ("b", 80)]]
        self.assertEqual(table(rows)[0]["direction"], "up")
        rows[1]["state"] = "excluded"
        self.assertEqual(table(rows)[0]["matched"], 0)


if __name__ == "__main__":
    unittest.main()
