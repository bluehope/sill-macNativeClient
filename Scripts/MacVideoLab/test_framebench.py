import unittest
from framebench import summarize
from gaps import gaps


class FrameTimings(unittest.TestCase):
    def arm(self, locked="false", fault="", missing=False):
        h=["VideoLab accounting 1 send"]
        v=["locked 501 "+locked,"event 502 config T0F 444-8 0 1 0","event 503 begin T0F"]
        for n in (1,2):
            i=(1<<24)+n
            for event,lag,stamp,val in [("capture",0,0,0),("submit",.002,0,n),("encoded",.01,n,n),
                                        ("send",.021,n,42),("processed",.026,n,42)]:
                if event=="processed" and missing: continue
                h.append(f"VideoLab trace {event} {n+lag} {i} {stamp} {val}")
            v.extend([f"incoming {503+n} {n} 42",f"frame {503+n+.035} {n} 42",
                      f"marked {503+n+.048} {i} 1"])
        v.extend([fault,"event 506 end T0F"])
        return next(summarize(h,v))

    def test_different_clocks(self):
        r=self.arm()
        self.assertEqual([r[k] for k in ("capture_to_submit95","encode95","queue95","send_processed95",
                                         "receive_admit95","admit_buffer95")],[2,8,11,5,35,13])
        self.assertEqual(r["buffer_ok"],1)

    def test_no_display_claim(self):
        for r in (self.arm("true"),self.arm(fault="pollGap 504 .3")):
            self.assertEqual(r["trace_ok"],1)
            self.assertEqual(r["buffer_ok"],0)

    def test_bracketed_stalls_only(self):
        host = ["VideoLab trace send 1 1 a", "VideoLab trace drop 1.1 2 -",
                "VideoLab trace waitKey 1.2 3 -", "VideoLab trace send 1.6 4 b",
                "VideoLab trace send 2.1 16777217 c"]
        viewer = ["frame 100 a", "event 102 begin first", "frame 103 a", "frame 103.7 b",
                  "frame 104.3 c", "event 106 end first", "event 107 begin second",
                  "frame 109 a", "event 110 end second"]
        rows = list(gaps(viewer,host))
        self.assertEqual(rows[0], ["first",700,600,0,0,1,1,0,"paired"])
        self.assertEqual(rows[1][-1], "unmatched")
        self.assertEqual(len(rows), 2)

    def test_missing_send_completion(self):
        self.assertEqual(self.arm(missing=True)["trace_ok"],0)


if __name__=="__main__":
    unittest.main()
