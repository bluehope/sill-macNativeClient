# Forward Mac trackpad magnification and rotation

PictureView only forwarded scroll and swipe. Forward signed AppKit deltas at the initial picture position using the existing pinch protocol. Close gestures on cancellation and focus loss. Check the host's pinch capability on both input routes. The installed 7544 host already advertises it.

No build or tests during the user hold. Pending checks include pinch in and out in Preview and Safari, a separate window and a secondary display, and losing focus mid-gesture.
