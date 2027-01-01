# Repeat desktop changes without a device

The offline generator in [Scripts/desktop-workloads](../../Scripts/desktop-workloads/README.md) covers still and edited text, mixed motion, occlusion and reveal, local damage, scrolling, resizing and switching. A pure check compares the retained image with a fresh repaint at every tick, including the first partial reveal. No runtime, wire or dependency changes.

Verified the pure check at two sizes and tick counts, all eight offscreen cases at 5120×2880 for 16 ticks, and forced versus scheduled software HEVC at 640×360 for 32 ticks. The covered case emitted five pictures with zero hidden refreshes. Every resize epoch started with a keyframe and parameter sets. Timing and bytes are diagnostics only.
