# OGPU MSDFText

Port of the upstream OGPU `msdftext` example: **don't panic** as animated
world-space distance-field text (black fill, orange outline) on white, with
the reference's `msdf-text` tweakpane reproduced as a native MicroUI pane —
same sections, control order, labels, defaults and live playback.

![rest frame](ogpu_msdftext_smoke.png)

## Build and run

```powershell
jaic -import_dir modules examples/ogpu-msdftext/main.jai -exe .build/ogpu_msdftext.exe
& .build/ogpu_msdftext.exe --frames 30
```

Assets load from the staged `assets/ogpu/msdftext/` tree beside the
executable (stage with `jacket build build_all.jai` or any other example
build, both of which copy `examples/assets` into `.build/assets`). The pane
uses the existing staged `assets/microui/ui.wgsl` and the Microui_WGPU
renderer's compile-time Noto Sans; the scene glyphs use the baked atlas
below. Presses inside the pane (or its open dropdown) go to the GUI,
everything else orbits/pans/zooms the camera; Escape quits.

Headless checks (validation, layout oracle, pixel gates, playback spans,
GUI drag/text edit, callback failure, partial-init cleanup):

```powershell
jaic -import_dir modules examples/ogpu-msdftext/smoke.jai -exe .build/ogpu_msdftext_smoke.exe
& .build/ogpu_msdftext_smoke.exe
```

The smoke writes `ogpu_msdftext_smoke.png` beside the executable as a visual
artifact (the rest frame, as shown above).

## Atlas provenance

- Bake input: `modules/Microui_WGPU/fonts/NotoSans-Regular.ttf`
  (SIL OFL 1.1, licence copied to `examples/assets/ogpu/msdftext/OFL.txt`),
  SHA-256 `478c558ea716033cd60c03438f628dfa75694dcf6b5f6d505a2f05fd2b4f3823`.
- Parameters: MTSDF, 48 atlas pixels per em, symmetric 16-pixel distance
  range (8px of field outside the outline, covering the 0.12em outline max),
  charset in `examples/ogpu-msdftext/charset.txt` (printable ASCII +
  Latin-1 + U+FFFD), resulting atlas 1024×512 (2 MiB as RGBA8).
- Generator: the environment that produced the checked-in assets had no
  `msdf-atlas-gen` binary or C++ toolchain, so the bake was done with
  `examples/ogpu-msdftext/bake_atlas.py` (fontTools outlines flattened to
  polylines, NumPy signed-distance fields per orientation class —
  cyan/yellow/magenta channels plus the true-distance alpha — shelf-packed,
  same JSON shape). Regenerate with:

  ```powershell
  python examples/ogpu-msdftext/bake_atlas.py
  ```

  The equivalent upstream-tool command, for a future rebake, is:

  ```powershell
  msdf-atlas-gen -font modules/Microui_WGPU/fonts/NotoSans-Regular.ttf -charset examples/ogpu-msdftext/charset.txt -type mtsdf -format png -size 48 -pxrange 16 -yorigin bottom -seed 1 -imageout examples/assets/ogpu/msdftext/noto-sans-regular.png -json examples/assets/ogpu/msdftext/noto-sans-regular.json
  ```

- The bundled JSON includes `atlas.distanceRangeEm` and explicit zero
  plane/atlas bounds for advance-only glyphs. The typed Jai loader requires
  these fields. The baker extracts horizontal pair advances from Noto Sans’s
  Latin GPOS `kern` feature into the JSON `kerning` array. The `AV` pair
  contributes −0.04 em. Full OpenType shaping is outside the layout API.
- `text.wgsl` is staged byte-for-byte from
  `ts-reference/ogpu/src/modules/text/text.wgsl` (SHA-256
  `CEDEC07F9197B48C89CC06A0A7DFBEF009111854806780082A86D8852F121A55`;
  verify with `Get-FileHash` on both files).

The font atlas is not embedded in the binary. The PNG and JSON are checked
in under `examples/assets/ogpu/msdftext/`, staged into `.build/assets/` by
the build/test asset copy, and loaded at runtime through executable-relative
asset paths (`Extensions/Assets.load_asset` for the JSON,
`Example_Support.load_rgba8` for the PNG), then uploaded as a texture — so
the executable needs the staged `assets/` tree beside it to run. (The pane
font is the opposite: `Microui_WGPU` embeds its TTF at compile time.)

## What it shows

- `font-atlas.jai` — JSON validation (MTSDF type, finite metrics, positive
  distance range, dimensions, unique code points, paired bounds), y-up
  plane / top-down UV normalization, and a single-mip linear RGBA8 texture
  (distance data is never sRGB; the PNG decode is straight, unpremultiplied).
- `text-layout.jai` — the upstream `layoutText` port: size 1, wrap width 4,
  centered, letter spacing −0.05, line height 1.1, greedy word wrap,
  kerning lookup, `?`/U+FFFD fallbacks, ink-hugging char/word/line boxes.
- `text-scene.jai` / `playback.jai` — instanced glyph quads (per-instance
  rect/atlas/ids/boxes), the 25-field material uniform block (176 bytes),
  straight-alpha blending with depth test on and writes off, culling off,
  all nine presets with the GUI split/mask/order/ease overrides, and the
  play/reverse/scrub timeline. Text edits build a candidate geometry first
  so a failed edit keeps the last valid text live. Equivalent commits
  reuse geometry, and unchanged material bytes skip the GPU upload.
- `gui.jai` / `input.jai` — the pane (dark app-owned style, Noto Sans at
  13px), pointer ownership routing, wheel-to-pane scrolling, keyboard/text
  feeding in whole-code-point chunks that fit MicroUI's 32-byte buffer, and
  the overlay encoded through OGPU's post-render callback
  (`renderer_frame`/`renderer_render_scene` post-render hook) so there is
  still one submit and one present per frame.

## Controls

| Section | Controls |
| --- | --- |
| `msdf-text` (expanded) | `wireframe`, `preset` |
| `split` (expanded) | `split`, `mask`, `order`, `ease`, `duration`, `stagger` |
| `playback` (expanded) | `play`, `reverse`, `replay`, `scrub`, read-only `progress` |
| `look` (collapsed) | `outline`, `text` |

Starting state matches the reference: `lines-slide` selected, split/mask
`lines`, order `start`, ease `expo.out`, duration 1.1, stagger 0.12,
outline 0, text `don't panic`, autoplay on. Selecting a preset refreshes
the split settings and replays. Duration and stagger replay as you drag.
Scrub pauses and seeks while the progress monitor follows the rendered
playhead. Outline changes the material live. Shift+click a number to
type a value, then press Return. Commit text with Return or by clicking
outside the text field. Type a literal `\n` for a line break.
