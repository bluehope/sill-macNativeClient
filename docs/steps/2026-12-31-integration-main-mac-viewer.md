**A single native macOS viewer against the current host (2026-12-31, local integration branch from 68619031).**

The `SillViewer` SwiftPM product links this revision of StreamProtocol. The AppKit window and
its controls are in Sources/SillViewer. MacViewerKit owns transport, the Keychain record,
HEVC sample construction, source selection and viewport geometry. A direct host address is
required. No host flag, client entitlement, port reservation or new wire kind is introduced.
The viewer has a separate bundle ID and Keychain service. The version in Info.plist comes from
the same checkout as the host. No archive of a previous client is needed.

## Build and use

```sh
swift build -c release
bash Scripts/make-native-viewer.sh "$PWD/.build/viewer-output"
```

Use a new output folder. The result is a locally signed app with a separate zip. It is neither
installed nor launched by the script. Use a current paired Sill host. 7473 is the editable
initial port in this local build. Enter the host's actual port and a 12-digit code on first use.
A blank code uses the verified Keychain entry for that host and port. A CLI host has an
in-memory identity and needs pairing again after a restart. A saved identity mismatch ends
the connection. Verify the host before entering another code.

The first window list selects Desktop. Pick a single window or advance displays from the
top bar. Click the picture to focus. Moving outside the picture while dragging clamps to
the picture edge. Focus loss releases held keys and buttons. The input-source button asks
an advertising host to switch between its Latin and alternate sources. While focused the
viewer also tries the local previous-source shortcut, derived from the earlier 5K
InputBinding and LanguageShortcut utilities. These are different from a general history of
three or more sources. The button remains available when macOS reserves the shortcut.
Locked and off-console sessions are view only in this iteration.

The Host menu can request a change to Retina capture or enable the host's Virtual Desktop.
These explicit changes may affect other devices and require confirmation in the viewer.
The host applies its normal availability, trust, lock, resource and persistence rules.
Use Show Virtual Desktop when available. Fit, 4K and 5K send viewport requests for
a desktop set to This Device. A physical screen does not change size. The toolbar reports
the video dimensions from HEVC, received frames per second and compressed payload Mbps.
It does not measure displayed FPS. The size control's tooltip reports the host's desktop
size when available. The software host clamps capture to 1x.

## Verification

```sh
SILL_VIEWER_TEST_HOST="$PWD/.build/release/SillHost" swift test -c release
```

The integration tests launch a temporary synthetic loopback host, require pairing, use an
in-memory device record, and enable software encoding, fake displays, no screen and no router.
Input goes only to the fake host's dry run. The test exercises authenticated reconnect after
a host restart with a temporary test identity, a subsequent saved connection and a wrong pin.
The renderer receives the same HEVC key samples that a test-only VideoToolbox decoder reads.
A headless renderer need not expose the displayed image. The tests check decoded dimensions
and renderer state, not physical panel output. AppKit layout is checked in a hidden window.

The synthetic host advertises 2560x1440@2, 1920x1080@2 and 1200x832@2 on viewport changes.
Its 1x software stream renders those point dimensions. An additional 5120x2880 synthetic
source at 1x exceeded the unchanged host's 1500 ms encoder watchdog in a loaded run.
The separate 5K test encodes a single generated sample in software outside the watchdog,
checks the keyframe requirement and decodes it through the sample path. Neither measurement
demonstrates sustained live 5K on a pair of Macs.

The product supports the current standard single-source HEVC stream. Experimental 4:4:4,
parallel virtual displays, private frame acknowledgements, the text-priority sender, refinement
tiles and login-key pacing require separate work. It does not claim support for every optional
feature in the mobile client. No private ALPNs or private message numbers are used.
