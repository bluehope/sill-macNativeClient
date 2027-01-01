# `desktop-workloads`

**Checks:** Every scheduled refresh changes the visible picture. Skipping rest and fully occluded animation gives the same pixels as redrawing on every tick. The first reveal uses current content. Text edits, mixed motion, a bounded patch, scroll overlap, size transitions and window switching have their own invariants. No wall-clock thresholds.

**Compiles:** `Scripts/desktop-workloads/Scene.swift` with `main.swift`. Uses only offscreen drawing. No capture, encoder, window server interaction or network.
