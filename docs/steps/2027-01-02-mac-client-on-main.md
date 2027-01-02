**The Mac client of #66, on today's main (2027-01-02, branch mac/66-on-main).**

Ashleigh Hopkins wrote Sill Viewer, a Mac that shows and controls another Mac, in #66 (October 2026,
docs/mac-client-plan.md). Main has moved on by almost 4,000 commits. This branch keeps her commits, merges main,
and gets the client to run against the host as it is now, before anything else comes back.

**Works:** pairing with a code over TLS, a pinned reconnect after the host restarts, the Desktop's picture, keys, and a
mouse's buttons, the middle and side ones too. `Tests/MacClientTests` does all of it against a synthetic host on loopback.

**Several windows live at once** (kinds 29 to 31, `SideStreams`): the host captures each window the client shows beside
the picked one, where it is on the Mac, at 15 pictures a second and the stream's own resolution, six at most. Clicking one
brings it forward and makes it the main stream. None is captured or sent while the Mac is locked. Unlike in #66, no window
moves to a display of Sill's own, and a window behind takes a scroll only where nothing covers it on that Mac: a covered one is raised first.

**The Desktop at the size of its window.** Main's Virtual Desktop already makes a display for the device that shows it, at
Retina, and follows that device's size. The client starts on it where the host has it turned on, and its menu has the switch,
the Virtual Desktop and the Mac's next display. The host changed in one place: the display's backing now holds the device's own
screen, so a window can grow to 5120 × 2880 in place. Before, it stopped at 4096 pixels and waited to be made again.

**A Mac with no screen** has the display Sill makes for it as its only one, and that follows the window too, in place, while the
Virtual Desktop is switched on. It is the Desktop's one window in the client.

**A session starts with that desktop,** in a window of its own, unless it brings back windows of the last one. Controls lie over
its top centre (`ControlBar`): windows, displays, Match Size, the picture's settings, the input source, the clipboard, the sound.
They take no room from the picture, and their pin hides them until the pointer is at the top centre.

**The input source switches on the other Mac.** With a stream focused, this Mac's own "Select the previous input source"
goes to the other Mac as what it means (main's `InputEvent.inputSource`), so the two Macs may use different shortcuts. It is
in the menu too.

**A connection that went comes back by itself.** The client ends a link that says nothing for 6 s, and checks it at once when
this Mac wakes up or changes networks. It then tries the Mac's addresses until it answers. Its windows stay meanwhile, their
last picture dimmed, and take up their streams again. They also stay while the other Mac is locked.

**The color is 4:4:4, 8 bits,** where the host's hardware encoder has it, so colored text is as sharp as black text. The menu
has 4:2:0 and the two 10-bit ones too. The client asks in its viewport (`Viewport.color`), and the host streams what every
connected device asks for, or 4:2:0 when they differ, in HDR, and where its encoder or the client's decoder refuses.

**Sound, Dock menus and badges.** The client plays main's own sound (kind 43) in place of #66's. Dock menus and badges are
#66's `DockMenus`, back in the host.

**Files go both ways** over main's own transfers: dropped on the picture, or with Get Files in the menu, whose files the person
at the other Mac picks. #66's live drags between the two Macs are not back.

**Each display in a window of its own, and displays added.** The host lists the Desktop's stops with their IDs, as #66's did, and
the client shows each in a window: the focused one is the Desktop, the others stream beside it. Its menu can also add up to six
displays to the other Mac, each at Retina and its own size (5120 × 2880, 3840 × 2160, 2560 × 1440, or a window's), change one's
size in place, and remove it. They go 30 s after the client left. Only Sill.app makes them, not the command-line host.

**A window's size follows both ways.** One resized on the other Mac resizes here, within about 0.2 s for the picked window
(`SettledWindowSize`), and the other way as before.

**A password typed fast at the lock screen keeps its letters** (`LoginKeyGate`).

**From the viewer in daily use before this one,** merged as it was where it could be:

- The other Mac's lock is said over its picture (`SessionNotice`).
- Refresh Picture starts the captures again on the other Mac (kind 42, #66's).
- The Virtual Desktop at its window's size, or at 4K or 5K whatever the window (`DesktopSize`).
- The shortcut for the input source: this Mac's own, ⌃Space, ⌃⌥Space or none.
- Workspaces: the windows and added displays open now, under a name, opened again in their places. Titles are kept as hashes.
  The name, and the folder for Get Files, are asked on the window in front, never for the whole app.
- Priority, for each display: while the link is behind, the resolution stays, or the picture gets smaller to keep moving
  (`Viewport.preferMotion`, `MacStreamRate`, `LinkPressure`). The display never changes for it.
- An added display at its window's size, and a small window to manage the added displays.
- The clipboard's parts: copies made here, copies made there, images, and its text once by hand.

Each is a file of the client's own, or nearly. In the host they took about 40 lines.

**Left out on purpose:** frame acknowledgements, a lossless patch over still text, and a tile cache. They were tried between
two Macs. They were off in the version in daily use, because scrolling answered later with them in the usual case.

**What changed to get here**

- The host and the iOS app are main's. The host gained the middle and side buttons.
- The client compiled 25 of the iOS app's files through symlinks, `StreamClient` above all. That file has since grown
  around the iPhone and iPad: linked as it is, the Mac target lacks 77 of the types it names (the camera, controllers,
  Pencil, Picture in Picture). So the client has session code of its own, about 850 lines: `SessionLink` (one
  connection), `StreamClient` (the session, with the names the windows and menus already used), `StreamClient+Macs`
  (finding and pairing) and `SavedMacs`. Two files of plain rules, `MacMenuState` and `TrackpadGestures`, are still the
  iOS app's own, through symlinks. No file of the iOS app changed or was copied.
- Left out of it for now: Direct Wireless, and `-SillConnect` at launch.
- `WindowList.desktopDisplay` is a stop's number in main and was a display's ID in #66. The ID is `desktopDisplayID`.
- `FileChunk` and `ClipboardImage` are main's names now, so #66's are `DroppedChunk` and `ViewerClipboardImage`.
- `Scripts/clipboard-check` tested #66's own host clipboard. Main has another, so it is gone.

**To try it beside another viewer,** with its own settings, device key and Dock icons:

```sh
SILL_CLIENT_ID=org.example.sill-trial SILL_CLIENT_NAME="Sill Trial" Scripts/make-client-app.sh
```

Checks: `SILL_VIEWER_TEST_HOST="$PWD/.build/debug/SillHost" swift test --filter MacClientTests` after
`swift build --product SillHost`. Run between two Macs on 2027-01-02: pairing and a reconnect, one
window for the Desktop, its display following the window at Retina up to 5120 × 2820 pixels, short text over the clipboard both
ways, an app's window and an added display beside the Desktop, a workspace opened again in its place, a file from Get Files with
the same checksum, the client back by itself about 4 s after its host started again and about 3 s after a cable was pulled for
Wi-Fi, the input source by a shortcut that is another one on each Mac, sound, the middle button, and the trackpad's pinch and
turn. Not yet tried there: a password typed fast at the lock screen. `SILL_VIEWER_TEST_WINDOWS=1` adds the test of several live windows. It
captures two small windows of its own, so it needs Screen Recording.
