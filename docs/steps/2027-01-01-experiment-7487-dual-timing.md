**Apply Virtual Fit immediately when selected from the menu (2027-01-01, branch `experiment/7487-dual-timing` from c0986637 with the local 7486 changes).**

The user has already chosen a settled size when clicking the menu item. Apply the same backing-pixel conversion immediately, cancel the pending task for that slot and retain the 260 ms delay for actual resize and backing notifications. Live resize still waits for the final event. The saved workspace now contains the fitted size even when saved on the same run loop turn.

The first local run failed one test because it looked up the fixed 4K menu title immediately after Fit. The updated test checks the expected title and persisted dimensions before yielding, restores both policies, checks the resize delay and verifies switching back to fixed 4K. All 65 MacViewerTests passed against a freshly built local host.

The separate SILL_DUAL_TRACE test patch only instruments the isolated command-line trial. It suppresses pointer posting and compares the computed point against a display's bounds. Keep this diagnostic binary out of distribution. No protocol or preference migration is needed for the Viewer change.
