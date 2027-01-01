# Mac Fit, individual windows and desktop priority

Local experiment on 68619031. The Mac viewer and CLI host are paired separately from the earlier builds. Public PR branches are unchanged.

## Viewer and host

- The CLI host with `--virtual-desktop=device` can resize its sole headless desktop in place. It allocates room for a 5K-wide backing, coalesces viewport events and keeps its only display if a mode fails. This path does not tear down the display to force a size.
- The Studio menu, status item and source picker reuse one AppKit window per window ID. Only the selected source is live. Other windows retain their HEVC picture. Incoming catalog thumbnails never replace it. Lock, loss of console or disconnection clears the open windows. A transparent full-size title bar leaves the name accessible to macOS.
- A paired viewer can send a bounded resize action over the existing window command only when the host advertises support. The host checks the active window ID, lock, staging and Accessibility before sizing it. The resize is a user edit to the app window. It persists when switching sources. It never replaces the desktop viewport. The catalog carries the actual size back, including a grid snap or minimum. The viewer ignores stale sizes during the round trip and takes the host size after 2.4 seconds.
- Only a single paired desktop session selects a stream policy. The viewer watches the excess round trip of a ping on the video connection. Under pressure, resolution priority keeps the requested raster and paces raw repaints to at most 20 per second. Motion priority fits transmission within 2560×1440 or 1280×720. The display stays at its original mode. This measurement does not include presentation latency. The earlier per-frame acknowledgement algorithm is not ported.
- The language shortcut follows the local symbolic hotkey by default. The menu can choose Control-Space, Control-Option-Space or turn forwarding off. It sends Sill’s input source action only for the focused source. No preferences are written to the system hotkey domain.
- Wire changes are optional, capability-gated and recorded in the local registry. No new message number was assigned. Host changes are opt-in on the CLI. Existing Sill.app hosts and earlier viewers do not advertise or request these features.

## Evidence and limits

The first Fit release matched five actual MacBook viewport sizes to the paired Studio host and video at 2×. The largest realized viewport was 2438×1318 points and received 4876×2636 pixels. A separate generated HEVC access unit covered 5120×2880 decoding. The synthetic decoder probe observes the sample sent to each sink, not a physical monitor.

In the Sync release a disposable AppKit fixture began at 700×450 points with 1400×900 video. The viewer changed it to 860×550 and received 1720×1100. The fixture then set itself to 660×420 and the viewer followed with 1320×840 video. The host logged one resize request. Other applications may refuse or round a request. The automated fixture needs the explicit local verification flag and the exact test bundle and title.

A software loopback host stayed in its simulated 2560×1440 point desktop while a synthetic delay produced 1280×720 video in motion mode and 2560×1440 in resolution mode. No real-link performance claim follows from this test. A follow-up should measure delivered frames, frame age, text edges and bitrate at identical Studio display sizes.

## Recheck

Run `SILL_VIEWER_TEST_HOST="$PWD/.build/release/SillHost" swift test -j 2 --filter MacViewerTests` after building the release CLI. Run `Tests/checks/run-all.sh repo-rules wire-registry wire-floor viewport-bounds desktop-displays virtual-desktop` for the relevant compatibility checks. Device checks stay separate from shell CI. No personal pairing data, screenshots or desktop window titles are needed in a patch.
