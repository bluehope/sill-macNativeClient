# Mac Viewer display selection and overlay (2026-12-31)

A 5K viewport alone leaves the host capturing its current display. The earlier
Mac Viewer could display a 5K request alongside a 1920×954 stream. The host
also has separate home and away capture settings. A 2x capture of that source
can yield 3840×1908 without ever selecting the Virtual Desktop.

The Retina menu has an explicit current-display action and three Virtual
Desktop choices. Fit uses the view's backing pixels. The fixed requests send
a 2560×1440 or 1920×1080 point viewport. When necessary the Viewer asks
once for permission to update the paired host's settings. It sends one
settings change, waits for both Retina settings and the named Virtual
Desktop in the window list, then requests that stop by name. A later
source choice, lock or closed transport cancels pending selection. There
is no blind next-display fallback. A size checkmark requires matching
received dimensions on the virtual stop. The toolbar reports received
pixels. “Retina on” describes the current capture setting. “Retina 2×”
requires the virtual geometry and received size to agree.

The picture is constrained to all four edges of the content view. A separate
floating panel overlays it for three seconds on entry. Dwell at the top
centre for 180 ms, or use View → Show Controls (Control-Command-T).
Leaving the panel hides it after 550 ms. Pin it with the pin button or
View → Keep Controls Visible. The chevron collapses it. The overlay never
resizes the video, and unchanged backing dimensions suppress layout reports.

Build with `bash Scripts/make-native-viewer.sh /path/to/new-folder`.
The Mac app has its own bundle ID and uses the same host-address/port
Keychain record as the previous Native Viewer. macOS may ask to allow access.
The SillHost CLI, defaults, pairing checks and wire format are unchanged.

Run the Swift tests with SILL_VIEWER_TEST_HOST set to a matching CLI path.
Both virtual configurations are covered, including a 1920×954 point
synthetic main screen with a preconfigured device-sized virtual screen.
Stock software encoding caps the buffers at 1x. An optional 2x run takes
a CLI built with the separate synthetic software Retina fixture and
SILL_VIEWER_TEST_RETINA=1. The AppKit tests use hidden windows and check
overlay placement, pinning, hover, status and stable picture dimensions.
