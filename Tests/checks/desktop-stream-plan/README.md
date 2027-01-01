# `desktop-stream-plan`

**Checks:** Desktop pacing and raster decisions honor the requested priority and restore the configured rate after pressure subsides.

**Compiles:** StreamProtocol, TextAdmission, TextPacer and DesktopStreamPlan with the local harness.

Run `Tests/checks/run-all.sh desktop-stream-plan`. The check uses the production viewport, tier and plan
types. It exercises valid and invalid pressure, resolution and FPS preference, receipt tiers, admission
and configured rate limits. A fixed-raster transition must restore the configured target when a compact
ACK stream gives way to RTT. Pacing changes alone preserve encoder identity. The repeated sequence checks
decisions only. Counting real encoder starts needs an instrumented host.
