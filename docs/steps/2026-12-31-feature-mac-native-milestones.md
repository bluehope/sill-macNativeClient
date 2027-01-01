# Native Mac milestones

This worktree uses the 7478 host and the 7473 Viewer, integrating the experimental
7474 color/detail support and 7475 instrumentation. Keep the existing releases,
pairing identities and ports separate. Use 7479 for the private test pair.
No production build includes the SILL_FINAL_FIXTURE compile flag.

Run Scripts/Milestones/check.sh for the selected policy tests and paired local
software-encoder integration tests. The --release option also assembles a separate
Host and Viewer. The runner records source checksums, build identity and test logs.
These checks do not establish interactive performance on two Macs.

M1 checks a progress report scoped to one ordered stream. No query goes to an
older host. The viewer compares the exact frame stamp with the last successful
renderer admission and escalates only for persistent mismatches. The login
path delays only physical key edges from a locked remote console. It checks
pairing and connection identity again before calling the existing handler.

Retain the opt-in sender recovery and HEVC features independently. Keep coalescing
off during normal use until the longer gaps observed with the 7478 trial are resolved.

## Build and tests

Run `Scripts/run-mac-milestones.sh release` for the local tests and an ad hoc
signed Viewer, Dock helper and an isolated CLI Host archive. No installer runs.
For the extra software Retina trial use `Scripts/run-mac-milestones.sh retina`.
This applies the previous synthetic-only capture override inside a fresh copy.
A watchdog trip fails that trial even if the image eventually arrives. The
shipping fallback remains 1x. The geometry variant shortens synthetic motion
to 250 ms and is a diagnostic only. The standalone `Scripts/MilestoneRetina/fit.py`
grades five actual window sizes from the Viewer or reads a redacted fixture.
The live mode creates or changes a desktop on the paired 7479 Host and requires
a separate interactive session. Leave it off for CI.

## Review boundaries

1. Locked input and ordered progress. Locked desktop interaction is limited to
   the paired session's own console and physical keys and pointers. Test with
   synthetic input only. Do not collect passwords, typed content or pairing codes.
2. Color negotiation and window restart policy. A requested format is verified
   against the received HEVC parameter sets. Keep the larger debounce disabled.
3. Extra surfaces. Explicit Studio.command opt-in, one paired connection owns
   its additional displays. The viewer requests at most two extra displays
   and three visible background windows. These limits are policy, not measured
   encoder capacity. An invisible display keeps its layout but stops capture.
   An inactive app window uses the last frame when streaming is not requested.
4. Mac services. Per-app Dock helpers and audio playback start off. Studio needs
   SILL_ENABLE_SOUND=1 to send audio and SILL_ENABLE_CLIPBOARD_IMAGES=1
   to share images. File transfers stay disabled. Manual text send, auto
   send, receive and two-way image sharing have separate controls. Clear
   subscriptions on lock or transport loss. Only share new local copies.
   App launch permission applies to one connection. The Mac login item is
   a separate local preference. Never activate it as part of a test.
   Remote menu actions carry the title, id, token and version. AppKit swipe
   events only reach the app when macOS does not consume them.
5. Workspaces are scoped to a host pin. Only hashed remote names and normalized
   window coordinates are used to match a window. Named layouts also carry
   display dimensions and mode. A new CLI identity needs a new pairing and
   workspace. Settings for main screens follow display order.
6. QoE uses per-renderer counter deltas on macOS 14.4 or newer. Two consecutive
   stressed intervals reduce the outstanding window from four to two. A stale
   report expires in three seconds. This is distinct from a frame receipt,
   which reports admission, and neither asserts physical presentation time.
   Cache references cover a single bounded lossless text region, after exact
   pixel comparison. A miss asks for the full patch. No screen-copy opcode is
   sent and HEVC remains the reference image.

For an isolated Mac with VideoToolbox hardware available, use
`Scripts/run-mac-milestones.sh hardware` to run the packaged Host on loopback.
It exercises 5K, 4K, Fit and return, followed by all four HEVC profiles and
a settled 444-8 detail, then repeats the display cycle. A last trial drops only video until a
reconnect. A reselect starts a new encoder generation and must not reset
the outstanding recovery deadline. Actual admission or explicit changes of
source, session or lock state cancel the pending repair. Require one retry,
one initial pairing and a fresh 5K decode. There must be one initial
repair action and one reselect. Both call the key request path. A request
less than two seconds after its predecessor may be suppressed. Count both
sent and rate-limited calls and check the elapsed time of a suppression. Mock input edges
before, during and after retry must total 2, 0 and 2. Timings reflect the
test observer and decoder, not presentation latency. The capture and input
are synthetic. The geometry-only software probe and the forced software
stress case are separate. They must never count as hardware performance.

The Mac service tests use two isolated pasteboards, a synthetic audio
source, an offline audio engine and a temporary Dock helper directory.
Check text and PNG in both directions, suppression of reflected writes and
the absence of old content after turning sharing on. Reconnect audio to
the previously paired server and verify decoded samples without using
speakers. A physical A/V sync or macOS permission test remains separate.

## Follow-up for 7479

Extra displays can independently follow the local content view in backing pixels.
A settled resize waits 260 ms and rounds to four pixels within 1280×720 through
5120×2880. A fixed size cancels pending Fit work. Changing the frame preference
preserves the current mode. Presets carry per-slot Fit flags and normalized frames.
A mode change reuses the virtual display, although capture and encoding restart.
Do not equate display retention with a zero-length capture gap.

The auxiliary sender tracks reference continuity per encoder on its send queue.
After an over-budget frame, it skips deltas and schedules one 240 ms retry.
An intervening key satisfies the pending retry. A receiver with no usable
reference may send a single existing MacSurface as a repair request, while
an array remains a complete subscription. Both requests require the original
paired owner, and repairs must match the exact running specification.
The receiver limits these requests to one per 500 ms for an unchanged surface.
A stale key of the wrong size cannot mark a newly selected display ready.

### Explicit two-Mac check

Run `bash Scripts/Milestones/dual/build.sh /path/to/new-folder` from the project
root on the Apple Silicon test client. The normal gate only runs offline
controller tests. For an authorized idle Studio with a single display,
the installed SSH controller can run
`python3 -B Scripts/Milestones/dual/live.py --temporary-dual-on-idle-studio HOST /path/to/new-folder`.
The temporary process uses its own in-memory identity, the private network
and port 7479. The client checks actual renderer pixels on the main and side
channels. It never sends keyboard or pointer events. It tests 5K plus 4K,
a 2400×1664 mode, a 4K return in motion mode, explicit hide and resume,
and removal. The checks use a protocol client, so physical mouse dragging,
focus, gesture delivery and visible UI quality need separate observation.
A host timeout backs up the controller's final cleanup. Compare initial and
final display modes and check for other connections before interpreting data.

## Display windows across a transport retry

The Viewer keeps only local extra display windows during retries on the
same pinned session. It removes rendered images, disables input and shows
a reconnect message. Closing a window while offline removes its slot. A
normal catalog and a paired connection are required for a new subscription.
A matching first keyframe enables input. The input source shortcut follows
the focused display, including auxiliary windows. Lock, console change,
identity change, capability loss and explicit disconnect discard the layout
in memory. Clipboard subscriptions and app launch permission never follow
a retry. A saved workspace is separate from this transient state.

The host still releases its displays on disconnect. Reacquiring the same
slot does not guarantee the same macOS display ID or the same window positions
on Studio. Do not infer recovery of remote app windows from this check.

Run `swift test -j 3 --filter DisplayResumeTests`. Offscreen windows use
the real menu and session queue. One case verifies a repeated retry, a
close during disconnect, stale size reports, fresh video before input,
lock and identity changes. The other round trips a named preset through
an isolated preferences key and resizes only its Fit display. Both cases
are required by the paired test runner. The offscreen test simulates
occlusion and uses no SSH, user clipboard or keyboard events.


## Late supplemental keyframes

Run `swift test -j 3 --filter testDualDecodedPixelsAndLateKeyAfterResize`
to route real gray HEVC frames through the main and auxiliary renderers.
Keep the primary at 5120×2880. Change the side slot from 5120×2880 to
3840×2160 and inject an old key for that slot. Only replace the existing
decoder configuration after checking its dimensions. A stale packet can
still require repair of the reference chain. The retained image must not
be flushed. Hide and restore the side slot. Inspect the decoded pixel
dimensions from independent probes. Hidden packet rejection proves
receiver behavior only. It cannot quantify remote encoder savings.

The private build gate requires the two display tests and this mixed
resolution replay. The opt-in hardware trial separately checks a fresh
5K decode after sustained loss. Log the actual number of wire requests,
coalesced requests, input edges and recovery intervals separately.

`RecoveryTests.testReselectInsideKeyRequestCooldown` delivers progress
reports at controlled intervals on an unstarted loopback client. The first
repair is followed by a reselect roughly 0.9 s later. Verify the actual
select message, one transmitted key request and one suppression. This is
a separate reproduction, not a reconstruction of an earlier failed trial.
