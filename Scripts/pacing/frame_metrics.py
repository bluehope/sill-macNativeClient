"""Per-session frame arrivals in the loopback pacing harness. No display or encoder needed."""
import math


def percentile(values, fraction):
    """Nearest rank. The caller supplies a sorted nonempty sample or gets a missing observation."""
    return values[math.ceil(fraction * len(values)) - 1] if values else None


class FrameMetrics:
    """Use monotonic nanoseconds for gaps. Age uses the harness host's wall-clock stamp."""
    def __init__(self, start):
        self.start = start
        self.last = self.first = self.first_key = self.last_fresh = None
        self.gaps = []
        self.ages = []
        self.keys = self.payload = self.invalid_ages = 0
        self.worst_fresh_gap = None

    def frame(self, now, age_ms, size, key):
        if self.last is None:
            self.first = now
        else:
            self.gaps.append((now - self.last) / 1e6)
        self.last = now
        self.payload += size
        if key:
            self.keys += 1
            if self.first_key is None:
                self.first_key = now
        if not math.isfinite(age_ms) or age_ms < 0:
            self.invalid_ages += 1
            return
        self.ages.append(age_ms)
        if age_ms <= 100:
            if self.last_fresh is not None:
                self.worst_fresh_gap = max(self.worst_fresh_gap or 0, (now - self.last_fresh) / 1e6)
            self.last_fresh = now

    def report(self, end):
        def elapsed(start, stop):
            return None if start is None or stop is None else (stop - start) / 1e6

        seconds = (end - self.start) / 1e9
        frames = len(self.ages) + self.invalid_ages
        summary = dict(seconds=seconds, frames=frames, keyframes=self.keys,
                       receive_fps=frames / seconds if seconds > 0 else None,
                       payload_bytes=self.payload,
                       payload_mbps=self.payload * 8e-6 / seconds if seconds > 0 else None,
                       first_frame_ms=elapsed(self.start, self.first),
                       first_key_ms=elapsed(self.start, self.first_key),
                       invalid_ages=self.invalid_ages,
                       gap_max_ms=max(self.gaps, default=None),
                       gaps_over_100ms=sum(gap > 100 for gap in self.gaps),
                       age_max_ms=max(self.ages, default=None),
                       fresh_gap_max_ms=self.worst_fresh_gap,
                       tail_ms=elapsed(self.last, end), fresh_tail_ms=elapsed(self.last_fresh, end))
        for name, samples in (("age", self.ages), ("gap", self.gaps)):
            ordered = sorted(samples)
            for rank in (50, 95, 99):
                summary[f"{name}_p{rank}_ms"] = percentile(ordered, rank / 100)
        return {k: round(v, 3) if isinstance(v, float) else v for k, v in summary.items()}
