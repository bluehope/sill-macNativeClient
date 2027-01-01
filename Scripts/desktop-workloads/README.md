# Desktop workloads

Generate the same sequence of desktop changes offline on macOS. This fixture has no capture permissions, account, window, device, media files or network prerequisites. It changes no Host or Viewer behavior.

```sh
Tests/checks/desktop-workloads/run.sh
Scripts/desktop-workloads/run.sh
Scripts/desktop-workloads/run.sh --case scroll --size 5120x2880 --ticks 16
Scripts/desktop-workloads/run.sh --case covered --encode --force-refresh
Scripts/desktop-workloads/run.sh --case covered --encode
```

## Cases

At the default 640×360, 32 virtual ticks cover eight quiet ticks, 16 action ticks and eight quiet ticks. The initial picture counts as a refresh.

| Case | Visible action | Expected refreshes |
| --- | --- | ---: |
| still | Static code page | 1 |
| text | Edit one line | 17 |
| mixed | Animated inset over stationary text | 17 |
| covered | Partly cover the moving inset, fully cover it, partly reveal it, remove the cover | 5 |
| patch | Toggle a 64×16 rectangle | 17 |
| scroll | Shift the page by six pixels per step | 17 |
| resize | Shrink in four steps and return to the original size | 9 |
| switcher | Switch to another page and back | 3 |

The video-like inset uses generated motion. The cover is opaque. The tick that first paints the full cover still needs a refresh. The next 13 hidden ticks need none. The first exposed area must show current motion. This models visibility in a synthetic composition. It does not detect occlusion in macOS.

## Reading the output

One JSON object per case. Pass one case name, 16–600 ticks and even dimensions from 320×180 to 5120×2880. Width and height describe the initial canvas. Each size change starts a new epoch. `pixels` sums **whole** frames rendered, including those with only a tiny patch changed.

- `--force-refresh` repaints every tick for a reference run. Otherwise compare visible scene state before drawing. The pure check independently paints every tick and compares bytes with the most recent scheduled picture.
- `--encode` additionally submits each rendered frame to the existing software HEVC CameraEncoder at 8 Mbps with timestamps in 1/60 s units. One frame is in flight. A new size requires a keyframe and parameter sets. Unsupported software configurations fail explicitly. `softwareHEVCBytes` sums encoded sample payloads, excluding separate parameter sets and transport overhead.
- `renderMs` and `encodeMs` are totals. Their P95 fields use nearest rank over emitted frames. Encoding includes buffer copies, session setup and the callback wait. The virtual clock never sleeps. Timing and byte counts vary by system. Compare repeated runs at equal settings and alternate order. Use pixel invariants for CI.

The numbers measure source work and optional compression. For network latency, real display pacing, app occlusion or visual quality after decoding, run a separate end-to-end test.
