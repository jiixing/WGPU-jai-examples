# Unified Microui_WGPU API for native and WASM

## 1. Architecture

Extend `modules/Microui_WGPU` with a portable, immediate-mode panel API. Jai owns application state and declares the same widgets on both platforms. Native builds draw the panel through MicroUI and WebGPU. Web builds use a JavaScript host to maintain persistent Tweakpane controls in the DOM.

```text
modules/Microui_WGPU/
    module.jai
    panel.jai             # Shared public types and API
    panel_native.jai      # MicroUI implementation
    panel_wasm.jai        # JavaScript host bindings
    renderer.jai
    commands.jai
    widgets.jai
    font.jai
    font_atlas.jai
    fonts/
```

Add compile-time selection for the panel backend in `module.jai`.

```jai
#load "panel.jai";

#if OS == .WASM {
    #load "panel_wasm.jai";
} else {
    #load "font_atlas.jai";
    #load "font.jai";
    #load "renderer.jai";
    #load "commands.jai";
    #load "widgets.jai";
    #load "panel_native.jai";
}
```

Keep the existing low-level renderer API available to native callers. The shared panel types must compile without MicroUI or FreeType. Tweakpane is the only panel backend on WASM. Browser DOM and CSS handle all panel text. There is no canvas UI fallback or backend selector.

### Existing uncommitted work

Implementation may revise the current uncommitted changes, including the Metals browser project and Microui_WGPU changes. Preserve the browser lifecycle, scene rendering, input support and unrelated work. Remove the untracked `bitmap_font.jai` and the WASM bitmap branches from the font and atlas sources during migration. Keep native FreeType and atlas behavior intact. No atlas optimization or texture upload API changes are needed for this feature.

## 2. Public Jai API

The Color panel in `examples/ui-example` uses a single UI import.

```jai
mui :: #import "Microui_WGPU";

Ui_State :: struct {
    panel: mui.Panel;
    color := mui.RGBA.{255, 0, 0, 255};
}

draw_ui :: (ui: *Ui_State) {
    panel := *ui.panel;

    if mui.begin(panel, "Color") {
        mui.label(panel, "Color");

        mui.row(panel, 2);

        if mui.button(panel, "Red") {
            ui.color = .{255, 0, 0, 255};
        }

        if mui.button(panel, "Green") {
            ui.color = .{0, 255, 0, 255};
        }

        mui.rgba(panel, "RGBA", *ui.color);

        mui.end(panel);
    }
}
```

Define `mui.RGBA` with four `u8` channels. Initialize the panel once and release it before destroying the GPU root.

```jai
if !mui.init(*ui.panel, root, format) return false;
defer mui.release(*ui.panel);
```

| API | Native implementation | Web implementation |
|---|---|---|
| `mui.init` | Create context, style and renderer | Allocate a panel handle |
| `mui.begin` | Open MicroUI window for evaluation | Create or retrieve a pane |
| `mui.end` | Finish window and command list | Finish synchronization |
| `mui.label` | MicroUI label | Read-only text |
| `mui.row` | MicroUI row layout | DOM layout hint |
| `mui.button` | Consume button submission | Consume queued activation |
| `mui.rgba` | Existing RGBA sliders | One Tweakpane color picker with alpha |
| `mui.rgb` | RGB sliders with alpha disabled | One Tweakpane color picker without alpha |
| `mui.slider` | Numeric slider and number field | Numeric binding with bounds, step and precision |
| `mui.header` | Collapsible header | Collapsible Tweakpane folder |
| `mui.reopen` | Reopen container | Show pane |
| `mui.release` | Release renderer, style and context | Dispose pane and listeners |

Treat `mui.end` as paired with a successful `mui.begin`. When a window is closed, the backend completes any required cleanup before returning false.

Include RGB, numeric sliders and collapsible headers in the first release for Metals. A header groups subsequent controls until the next header or panel end and returns its expanded state. Keep the header itself alive when collapsed. Return a change flag from color and numeric controls so callers can avoid writing rounded display values back to scene state.

Reserve checkboxes, dropdowns and nested folders for future extensions.

```jai
mui.checkbox(panel, "Wireframe", *wireframe);
mui.dropdown(panel, "Material", *material, materials);

if mui.folder(panel, "Lighting") {
    mui.slider(panel, "Intensity", *intensity, 0.0, 1.0);
    mui.end_folder(panel);
}
```

## 3. Backend implementation

### Native

Move reusable lifecycle responsibilities from `examples/ui-example/ui.jai` into the module.

- Let `Panel` own a stable MicroUI context, style and renderer. Preserve font configuration and restore the caller's active context after evaluation.
- Preserve ordered pointer handling, window dragging, closing and reopening. Reuse the existing widgets and command renderer.
- Expose a panel rendering operation that contributes the overlay draw to the application's frame. Keep pipeline staging, validation, publication and cleanup coordinated with the scene's format rebuild.

### WebAssembly

Implement the same panel operations through synchronous Jacket host imports. Store a numeric handle and widget identity state in the WASM panel. Compile out MicroUI imports, UI GPU resources, overlay draws and UI pipeline rebuilds in both examples. WebGPU renders the circle and Metals scenes only. The browser builds must exclude UI font data, atlas initialization and uploads, and the MicroUI shader. Report a missing Tweakpane host as a startup error.

```text
Jai application
       │
 Microui_WGPU
       │
       ├── Native
       │     └── MicroUI → WebGPU
       │
       └── WASM
             └── JS host → Tweakpane → DOM
```

## 4. Shared JavaScript wrapper

Keep the reusable Tweakpane wrapper alongside the existing browser hosts.

```text
wasm-project/
    shared/
        loader.mjs
        tweakpane_host.mjs
        package.json
        package-lock.json
    metals/               # Adapt the existing browser project
    ui-example/
        jacket.toml
        build.sh
        index.html
```

Install Tweakpane and esbuild in the shared directory. Export host functions matching the portable API.

```js
export function createTweakpaneHost() {
    const panels = new Map();

    return {
        functions: {
            mui_create,
            mui_begin,
            mui_label,
            mui_row,
            mui_button,
            mui_color,
            mui_slider,
            mui_header,
            mui_end,
            mui_reopen,
            mui_release,
        },
    };
}
```

Register the wrapper in the shared loader before WASM instantiation.

```js
if (document.body.dataset.ui === "tweakpane") {
    const { createTweakpaneHost } =
        await import("./tweakpane_host.mjs");

    Object.assign(
        host.functions,
        createTweakpaneHost().functions,
    );
}
```

Set the page flag for both ui-example and Metals. Other examples can omit the host entirely.

```html
<body data-wasm="ui-example.wasm"
      data-ui="tweakpane">
```

Follow the existing phong-reflection web build. Run `jacket build --target web`, install locked dependencies with `npm ci` in the shared directory, and bundle the wrapper as an ES module into the example's web output. Copy each page, shared hosts and its scene assets. Remove the Metals build step that copies `assets/microui/ui.wgsl`. The deployed page needs no CDN or runtime npm installation.

### State synchronization

- Assign stable IDs within each panel. Cache Tweakpane controls by ID and reuse them across frames.
- Queue browser interactions in chronological order. Replay one event per Jai widget evaluation before rendering so widget declaration order cannot reorder preset clicks and slider edits.
- Refresh bindings when Jai changes values. Suppress events caused by programmatic refreshes.
- Dispose removed widgets after a completed evaluation and release all listeners when the panel is destroyed.
- Read WASM memory only during host calls. Copy strings and values needed later. Never retain Jai pointers or typed-array views across calls.
- Keep the DOM panel separate from the canvas so panel gestures stay within the UI.

## 5. Migration and verification

Use `examples/ui-example` as the first consumer. Replace direct MicroUI widget declarations with the portable API, share the Color panel and circle state, and add a browser entry point and Jacket build configuration.

Migrate `examples/metals` in the same change so its WASM build remains usable when the renderer becomes native-only. Share the Steel material controls across targets. Preserve both RGB rows, all five numeric controls with their existing ranges, steps and precision, the collapsible header and scrolling. Write back only edited channels and values.

- Run native smoke tests through Jacket. Adapt renderer-specific checks to panel ownership and retain coverage for input, resource cleanup and format rebuilds.
- Verify Red and Green presets, RGBA editing, R/G shortcuts, closing and W to reopen on both targets.
- Test interleaved preset clicks and slider edits within one frame. Confirm the final color follows event order and idle frames never repeat an activation.
- Confirm the browser draws only the circle through WebGPU, reuses Tweakpane controls and disposes them on release.
- Build both browser projects with Jacket. Inspect outputs and GPU resource creation to confirm no embedded UI font, UI atlas, UI shader or overlay pipeline. Verify browser text remains visible after resizing.
- Test Metals on both targets. Verify numeric bounds and step sizes, collapse and expand, independent color edits, and zero material writes from idle UI frames.
- Regression-test native OGPU MSDF text and OGPU stencil with the existing low-level API. Check that pages without the Tweakpane flag load without its bundle.

The Jai snippets describe the proposed API. Verify the foreign declarations against Jacket's host convention during implementation.
