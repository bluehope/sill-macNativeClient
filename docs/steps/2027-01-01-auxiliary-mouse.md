# Forward middle and side buttons from the native Mac Viewer

The installed 7544 PictureView handles primary and secondary presses only. Its host has no auxiliary pointer actions. This change requires both endpoints. The Viewer checks WindowList.macAuxiliaryMouse before sending on the desktop, a window or an extra display. Older hosts receive no new pointer actions. No new message kind is needed.

Button numbers 2, 3 and 4 keep their AppKit identities through Quartz down, drag and up. The target application decides how to interpret them. A driver or system gesture binding can consume them before AppKit. A waking press has its own matching release. Losing focus releases held buttons, and a departing connection releases only its own auxiliary buttons.

User hold in effect. No builds or tests executed. When resumed, check the wire registry, wake and release handling, pointer deltas, and Mac Viewer input fixtures. On devices, check a middle click on a link, drag beyond the video, side buttons, simultaneous modifiers, loss of focus and disconnect. Repeat for a remote window and a second display. Check the older host separately.
