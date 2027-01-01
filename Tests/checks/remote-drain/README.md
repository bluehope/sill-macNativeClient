# `remote-drain`

**Checks:** An opt-in solo remote retry is deferred while busy or sharing the stream, rechecked on wake and consumed at most once per drop.

**Compiles:** `Sources/SillHost/DrainRecovery.swift` and this directory’s `main.swift`.

Repeated drops within 800 ms of recovery increase the minimum spacing up to
two seconds. Check both sides of the deadline against the later of the last
request and keyframe, then verify that a healthy interval resets the spacing.
