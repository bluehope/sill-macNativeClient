**Restrict renderer statistics to observation (2027-01-01)**

An aggregate of frame count, drops, corruption and average delay cannot locate a
stall in decode or composition. Keep it separate from Frame ACK. The host no longer
feeds kind 206 into the outstanding-frame budget. New viewers require a positive
`macQoEObservation` advertisement, so legacy receivers of these messages cannot
unintentionally change pacing. Text cache repair remains independent.

The Viewer samples only while authorized on the selected stream. With the option
enabled, Diagnostics shows the last renderer interval and cumulative report count
and bytes, including message headers. Clear the interval on stream changes,
revocation, reconnection or disable. No per-frame decode timestamps are inferred.

Run `Tests/checks/run-all.sh wire-registry wire-floor lock-policy`, then the Mac
viewer tests. The hardware loopback test for the preconfigured desktop uses
`SILL_VIEWER_TEST_HARDWARE=1 SILL_VIEWER_TEST_RETINA=1 SILL_VIEWER_TEST_COLORS=1
SILL_VIEWER_TEST_FEEDBACK=1` with `SILL_VIEWER_TEST_HOST` pointing at the CLI.
For the previous compatible host add `SILL_VIEWER_TEST_LEGACY_QOE=1`. Both cases
exercise cache repair and continued frame receipts with reports disabled.
