# Follow a synthetic frame across the two Macs

Private 7475 branch from 42b40807. Leave the installed Viewers and Hosts alone. Use Scripts/MacVideoLab/paired.py with the isolated generated 5K source. The lab records host capture, submit, encoded, backlog decisions, send and local completion, then receiver admission and sampled renderer buffers. Pair by frame token and generation. Only subtract times on one machine. Never collect typed text or user images. No new wire kind.

Compare the normal ACK charge at encode with SILL_LAB_COUNT_AT_SEND=1 on the sending peer. Keep the default. In four reversed-order passes, all 1,201 incoming frames matched across 20 windows. Variance in the no-ACK control and larger worst gaps in the combined arm prevent a speed claim. The initial marker reader missed compressed surfaces. Do not infer display times for those runs. With a small BGRA crop for readback, six additional windows matched 244 frames with 167 distinct renderer observations. Six trace-off windows are a separate control.

Scripts/MacVideoLab/gaps.py excludes gaps at clip edges and refuses to join across generations. Of 17 bracketed admission gaps of at least half a second, all spanned a sender drop and 16 spanned a wait for a keyframe. Investigate recovery after backlog clears under a bounded retry budget. Repeat on an unlocked desktop before adopting any change.

Validation included 24 MacViewer tests, four analyzer tests and the repo-rules, wire-registry, wire-floor and lock-policy checks. Production capture, physical display latency and interactive text quality are still untested here.
