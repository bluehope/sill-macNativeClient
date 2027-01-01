# `text-admission`

**Checks:** Early hold of large pending frames, the 20 fps limit and its release, receipt order, and timeout recovery on a fixed desktop.

**Compiles:** `Sources/SillHost/TextAdmission.swift`, `Sources/SillHost/TextPacer.swift`, `Sources/SillHost/AgeBudget.swift` and this check’s `main.swift`.

Run `Tests/checks/text-admission/run.sh` to exercise the fixed desktop policy with a deterministic monotonic clock. The existing age budget retains the missing-receipt timeout. The controller may hold a large pending picture early, enter a 20 fps ceiling, and leave that ceiling after sustained prompt receipts including small text updates.

The additional admission path is off by default. Use SILL_MAC_VIDEO_LAB=1 and SILL_TEXT_ADMISSION=hold, cadence or 1 (both). It requires one paired peer requesting frame control and a resolution-priority desktop (also the default on a fixed desktop). This replaces RTT-based text pacing for that stream. Motion priority and window streams keep their existing policies.
