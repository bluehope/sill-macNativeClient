# Follow the selected window between catalog polls

Keep this off unless explicitly testing with SILL_WATCH_WINDOW_SIZE=1 on the host. Only one unstaged, ordinary window is sampled. Compare the rounded capture size at 100 ms intervals, skip unavailable targets and rebuild on the existing selection path after two equal mismatches. The switch cancels the old watcher. Do not reconfigure an active SCStream. The existing full-screen, staged and desktop paths keep their behavior.

Check Tests/checks/settled-window/run.sh and Tests/checks/capture-scale/run.sh. Compare both directions on the same display. Count restarts and time to the last correct size as well as gaps. Do not infer display success from a resize acknowledgement alone.
