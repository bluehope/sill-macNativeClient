**A Mac with no screen: its display follows the device that shows it (2027-01-02).**

The display Sill makes for a Mac with no screen was made at the size of the device that asked for it and kept that size: an iPad
turned upright, or a window resized, got its picture with bars until the host started again. With the Virtual Desktop switched
on, that display now follows the device in place, by the Virtual Desktop's own rule and timing (`followVirtualDesktop`), since
it is the same display in its other role. It gets the same backing (`VirtualDesktopSize.backing`), so nothing is made again and
no window moves. With the switch off nothing changes. Never while the Mac is locked.

Checked by `Scripts/headless-check/live.py` `turned` and `turnedoff` on a test host, which only says it makes the display. Between
two real Macs, one a Mac Studio with no screen, with a Mac as the device: a resize took 0.34 to 0.42 s. Not tried with an iPad.
