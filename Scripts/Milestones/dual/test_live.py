"""No SSH, network, screen or pairing access. Cover the gate and finally paths."""
import subprocess
from pathlib import Path
import unittest
from unittest import mock
import live


class TrialTests(unittest.TestCase):
    def exercise(self, mode, expected):
        observed = []
        guards = []
        def run(argv, **kw):
            if argv == ["trial/Probe"]:
                observed.append("probe")
                if mode == "crash":
                    raise subprocess.CalledProcessError(3, argv)
                return
            body = argv[-1]
            if argv[2] == "copy":
                if mode == "failed-copy":
                    return subprocess.CompletedProcess(argv, 1, "")
                out = ""
            elif body.startswith("system_profiler"):
                out = "Resolution: 1920 x 1080\nOnline: Yes"
                if mode == "multiple" or (mode == "leak" and "stop" in observed):
                    out += "\nResolution: 3840 x 2160\nOnline: Yes"
            elif "SSH_CONNECTION" in body:
                out = "192.168.100.5"
            elif "mktemp" in body:
                out = "/Users/test/Library/Caches/SillTrial7479.a1b2c3d4"
            elif "open -g" in body:
                out = "locked" if mode == "locked" else "started"
            elif "cat once" in body:
                out = "busy" if mode == "busy" else "0" * 12
            elif "lsof" in body:
                guards.append(body)
                out = "ok"
                if mode in ("prelocked", "prebusy", "unknown"):
                    out = {"prelocked": "locked", "prebusy": "busy", "unknown": ""}[mode]
                elif mode in ("race", "relock") and len(guards) == 2:
                    out = "busy" if mode == "race" else "locked"
            elif "touch stop" in body:
                observed.append("stop")
                out = "stopped"
            elif "rmdir" in body:
                observed.append("removed")
                out = ""
            else:
                self.fail(body)
            return subprocess.CompletedProcess(argv, 0, out)
        with mock.patch.object(live.sp, "run", side_effect=run), mock.patch.object(live.time, "sleep"):
            if mode == "ok":
                live.perform("studio", Path("trial"))
            else:
                with self.assertRaises((RuntimeError, subprocess.CalledProcessError)):
                    live.perform("studio", Path("trial"))
        self.assertEqual(observed, expected)

    def testStopConditions(self):
        for mode in ["prelocked", "prebusy", "unknown"]:
            with self.subTest(mode=mode):
                self.exercise(mode, [])
        for mode in ["locked", "busy", "race", "relock", "failed-copy"]:
            with self.subTest(mode=mode):
                self.exercise(mode, ["stop", "removed"])
        self.exercise("multiple", [])

    def testCleanup(self):
        for mode in ["ok", "crash"]:
            with self.subTest(mode=mode):
                self.exercise(mode, ["probe", "stop", "removed"])
        self.exercise("leak", ["probe", "stop"])


if __name__ == "__main__":
    unittest.main()
