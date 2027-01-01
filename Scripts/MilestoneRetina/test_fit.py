import unittest
from fit import assess


class Fit(unittest.TestCase):
    def setUp(self):
        self.rows = []
        for n in range(5):
            w = 900 + n * 100
            self.rows += [f"set {w}x800", f"viewport {w}x800",
                          f"received {2*w}x1600 host={w}x800@2 shown=true locked=false windows=2 renderer=1"]
        self.rows.append("fit check complete")

    def test_all(self):
        self.assertEqual(len(assess(self.rows)), 5)

    def test_bad(self):
        for change in ["locked=true", "ended x", "", self.rows[2], self.rows[5].replace("2000x", "1000x"),
                       self.rows[5].replace("renderer=1", "renderer=2")]:
            rows = self.rows.copy()
            rows[5] = change
            with self.assertRaises(ValueError):
                assess(rows)
        with self.assertRaises(ValueError):
            assess(self.rows[:-1])
        with self.assertRaises(ValueError):
            assess(self.rows[:3] * 5 + [self.rows[-1]])


if __name__ == "__main__":
    unittest.main()
