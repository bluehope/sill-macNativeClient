# Sill Studio Menu 7544

The SillStudio product adds an AppKit status item and a SwiftUI popover. The Apple silicon app runs the same executable in a private worker process for each Host start. HostShutdown restores displays and releases input on stop or loss of the controller. The status process stays available after a stop. No login item or Terminal is required.

The worker uses the 7544 HostConfig.standard values and the Studio.command capability flags for 5K, HEVC and window control. It retains the CLI negotiation mode because the stock menu target suppresses these Mac extensions. The launcher removes inherited SILL_ overrides, keeps the Internet option disabled and requires pairing. MemoryIdentityStore lives only for the duration of that Host process. The UI explicitly requests a pairing window. A private socket pair carries status, offers and user actions. No credentials enter arguments, disk logs or the status tooltip.

Build using Scripts/Milestones/make-studio-menu.sh with a new output folder and the path to AppIcon.icns from the 7544 Viewer. Launch the app normally to open the popover or use --standby to add only the status item. Host start is always explicit. Stop the menu Host before starting the original 7544 Terminal launcher. Keep the original Viewer.

Release packaging and the installed binary were checked. The app was opened in standby on Studio. User-requested hold covers real pairing, permissions, session and start/stop trials and all benchmarks.
