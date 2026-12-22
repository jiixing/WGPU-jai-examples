# Unified UI — final handoff

Implemented [the plan](../plan/unified-ui.md) in Microui_WGPU. Its module
entry point selects panel_native.jai or panel_wasm.jai. The two files
provide the same positional API directly. Only native builds load MicroUI,
FreeType, the UI pipeline and font atlas. Both examples use the shared
JavaScript host, npm lockfile and browser WebGPU setup. The old untracked
bitmap file was moved out of the workspace to /tmp/unified-ui-retired-bitmap_font.jai.

## Verification

Jacket 0.47.0 is installed under /home/linuxbrew/.linuxbrew/bin.
For this Linux container the windowed executables linked using
LIBRARY_PATH and LD_LIBRARY_PATH pointing to
/tmp/unified-glx/usr/lib/x86_64-linux-gnu. On a fresh machine provide
libglx-dev. The native checks used offscreen rendering. No desktop
display or hardware GPU was exercised.

- Jacket built both native main and smoke targets with -import_dir modules.
  Offscreen UI passed 167 checks and Metals passed 110, both leak-free.
- Both wasm-project build scripts passed. Only scene assets were staged.
- CHROME_BIN=/tmp/chromium npm --prefix wasm-project/shared test passed
  on both examples. See the shared README for running on another machine.
- Rebuilt and opened Triangle in Chromium. It ran without requesting Tweakpane.
- git diff --check passed. No commit was made.

The two unrelated OGPU examples remain blocked by the pre-existing
dependency API mismatches reproduced in [stage 5](unified-ui-05-browser-checks.md).
Temporary paths are local to this session.
