**Choose the Mac desktop raster and bitrate together (2027-01-01)**

A compact stream driven by frame receipts caps the encoder at 750 kbps.
If the receiver then selects the same size through RTT, comparing the raster alone
keeps the stale cap. Resolve each viewport once after reading both parts. Compare the
resulting raster and target with the running encoder at the existing delayed recheck.
Keep pacing in place. A changed configuration invalidates queued decisions from the old one.

Run `Tests/checks/run-all.sh desktop-stream-plan text-admission stream-rate`.
For an opt-in single Mac desktop with adaptive motion, delay receipts until the compact
stream is running, then disable receipts at the same congested RTT level. Expect one
return to the configured target at the same size. Resending the viewport must not restart
the encoder. This does not turn on receipt-driven motion or change wire fields.
