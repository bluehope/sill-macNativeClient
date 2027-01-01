# Count completed video arrivals in the pacing device

Pass --frame-metrics to device.py or in the final device argument group of
Scripts/pacing/run.py. Each connected session ends with a timestamped
`frame-metrics ` line followed by a JSON object. Check the closed field for
`done`. A reconnect starts a new interval. Default logs and ClientStats stay as before.

The device counts complete kind-1 payloads and keyframes. It divides frames
and payload bits by connected seconds including startup (receive_fps,
payload_mbps, decimal units). This excludes wire overhead. Age compares a
synthetic timestamp to the local wall clock on loopback. Invalid ages still
count for bytes, arrivals and gaps. They increment invalid_ages and do not
qualify as fresh. A positive clock jump can still bias age.

Read age and interarrival gap p50/p95/p99 as nearest ranks in milliseconds.
Gaps and startup use monotonic time. A fresh frame has valid age at most
100 ms. Inspect first_frame_ms, first_key_ms, fresh_gap_max_ms, tail_ms
and fresh_tail_ms together. Missing endpoints yield null. A stream can
stop with no subsequent gap. Two frames can complete in the same read.

These statistics end at receipt. Rendering and input need separate clocks.
Opting in retains arrival samples in memory for the duration of the session.
Run the arithmetic checks with python3 -B Scripts/pacing/test_frame_metrics.py.
