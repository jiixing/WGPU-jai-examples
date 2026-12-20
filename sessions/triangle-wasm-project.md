# Handoff: shared triangle WebAssembly project

## Objective

Make `wasm-project/triangle` build the browser triangle from the shared
`examples/triangle/main.jai` entry point instead of maintaining a duplicate
browser-only `main.jai`, while preserving native windowed behavior.

## What changed

### Shared triangle entry point

- `examples/triangle/main.jai`
  - Guarded native-only `Example_Support` and `Input` imports with
    `#if OS != .WASM`.
  - Split `main` into native argument parsing/window launch and a WASM
    `run_browser()` path.
  - Kept the native `run_window()` implementation under `#if OS != .WASM`.
  - Added `run_browser()` for WASM: creates the WebGPU instance/surface,
    requests adapter/device, initializes `T_WGPU`, configures the canvas
    context, creates the shared triangle pipeline, renders frames, handles
    resize/rebuild states, drains WebGPU events, and presents through
    `webgpu_present`.
  - Reuses the shared shader, vertex, pipeline, and frame code in
    `examples/triangle/triangle.jai`.

- `wasm-project/triangle/`
  - Deleted the duplicate `wasm-project/triangle/main.jai`.
  - Updated `jacket.toml` entry to `../../examples/triangle/main.jai`.
  - `build.sh` still runs `jacket build --target web`, copies the custom
    `index.html` into `target/out/web/debug`, and produces `triangle.wasm` plus
    the browser host files.

- `examples/triangle/README.md`
  - Updated the browser build section to document that it uses the shared
    cross-platform `main.jai` and `triangle.jai`.

### T_WGPU WebAssembly support

- `modules/T_WGPU/canvas.jai`
  - Added drawable-size helper using `webgpu_canvas_size()` on WASM and
    `webgpu_window_size()` natively.
  - Added presentation helper using `webgpu_present(surface)` on WASM so each
    frame waits for the browser animation frame, while native still uses
    `wgpuSurfacePresent`.
  - Allowed `configureContext` on WASM without a native window handle.
  - Replaced direct window-size/present calls with the platform helpers.

- 32-bit WASM size/count compatibility
  - Replaced hard-coded `u64` size/count casts with `cast(Native_Size)` where
    the WebGPU binding expects 32-bit values on wasm32:
    - `modules/T_WGPU/buffers.jai`
    - `modules/T_WGPU/storage_buffers.jai`
    - `modules/T_WGPU/index_buffers.jai`
    - `modules/T_WGPU/scalar_storage.jai`
    - `modules/T_WGPU/texture_upload.jai`
    - `modules/T_WGPU/buffer_readback.jai`
    - `modules/T_WGPU/pipeline_native.jai`
    - `modules/T_WGPU/compute_pipeline.jai`
    - `modules/T_WGPU/bind_groups.jai`
    - `modules/T_WGPU/bind_group_layout.jai`
    - `modules/T_WGPU/bind_group_entries.jai`
    - `modules/T_WGPU/reflected_bind_groups.jai`
    - `modules/T_WGPU/reflected_pipeline.jai`

- Jacket 0.47 reflection compatibility
  - Removed checks against `Struct_Status_Flags.INCOMPLETE`, which no longer
    exists in Jacket 0.47:
    - `modules/T_WGPU/uniform_infer.jai`
    - `modules/T_WGPU/uniform_layout.jai`
    - `modules/T_WGPU/vertex_layout.jai`

- Browser runtime bind-group layout fix
  - `modules/T_WGPU/bind_group_layout.jai`
  - `modules/T_WGPU/bind_groups.jai`
  - `modules/T_WGPU/reflected_pipeline.jai`
  - Explicitly `memset` each `WGPUBindGroupLayoutEntry` to zero before
    populating the active member.
  - Reason: Jai default initializers set unused nested layout structs to
    `Undefined` instead of the C API's `BindingNotUsed` zero value. The
    browser WebGPU host reads all members, so Chrome rejected
    `storageTexture: {}` with a missing required `format`.

## Validation

### Web build

From `wasm-project/triangle`:

```sh
rm -rf target
./build.sh
jacket check --target web
```

Both succeeded. Output includes:

- `target/out/web/debug/triangle.wasm`
- `target/out/web/debug/loader.mjs`
- `target/out/web/debug/index.html`
- generated browser host files

### Browser runtime validation with Hemuli

Hemuli was installed globally from
`https://github.com/DougLilliequist/hemuli`, its skill was installed at
`~/.config/opencode/skills/hemuli/SKILL.md`, and its MCP server was registered
in `~/.config/opencode/opencode.json`.

This container has no hardware GPU, so Hemuli needs the SwiftShader Vulkan
flags for a WebGPU adapter:

```sh
hemuli wasm-project/triangle/target/out/web/debug \
  --flag=--enable-unsafe-webgpu \
  --flag=--enable-features=Vulkan \
  --flag=--use-angle=vulkan \
  --flag=--use-vulkan=swiftshader \
  --flag=--use-webgpu-adapter=swiftshader \
  --flag=--disable-vulkan-surface \
  --wait idle --wait 5000 \
  --shot /tmp/opencode/triangle.png
```

Result: `ok: true`, no failures, no page/GPU/HTTP errors, non-blank
screenshot showing the RGB triangle, and `rafCallbacks` advancing. The
console reports the expected canvas/surface configuration.

Hemuli also required installing missing Chromium/Vulkan runtime packages in
this environment (`libxcomposite1`, `libxdamage1`, `libxfixes3`, `libxrandr2`,
`libasound2t64`, `libatk1.0-0t64`, `libatk-bridge2.0-0t64`, `libatspi2.0-0t64`,
`libgbm1`, `libxkbcommon0`, `libcups2t64`, `libvulkan1`,
`mesa-vulkan-drivers`, `vulkan-tools`).

### Static server

`http-server` is running in the background serving the built directory:

```sh
http-server wasm-project/triangle/target/out/web/debug \
  -a 0.0.0.0 -p 8080 -c-1 --cors
```

Verified `http://127.0.0.1:8080/` and `/triangle.wasm` return `200 OK`.

### Native validation status

`jaic -check -import_dir modules examples/triangle/main.jai` still stops on a
pre-existing unrelated issue:

```text
modules/Example_Support/window.jai:117:5: error[module-standard-library-internal]:
standard-library internal sources are private
        X11_Connection :: #import "internal/window/connection";
```

This is not caused by the triangle changes. Native runtime behavior could not
be validated in this environment until that `Example_Support` import is
addressed separately.

## Remaining work / notes

- Validate native `examples/triangle/main.jai` once the `Example_Support`
  private-stdlib import issue is fixed or worked around.
- Test the browser build on a machine with real WebGPU hardware (Hemuli's
  SwiftShader run verifies correctness, not hardware performance).
- Keep `wasm-project/triangle/index.html` expecting `triangle.wasm` and
  `loader.mjs` if the build output naming changes in future.
- `wasm-project/triangle/target/` is ignored by `.gitignore`.

## Files touched

- `examples/triangle/main.jai`
- `examples/triangle/README.md`
- `modules/T_WGPU/bind_group_entries.jai`
- `modules/T_WGPU/bind_group_layout.jai`
- `modules/T_WGPU/bind_groups.jai`
- `modules/T_WGPU/buffer_readback.jai`
- `modules/T_WGPU/buffers.jai`
- `modules/T_WGPU/canvas.jai`
- `modules/T_WGPU/compute_pipeline.jai`
- `modules/T_WGPU/index_buffers.jai`
- `modules/T_WGPU/pipeline_native.jai`
- `modules/T_WGPU/reflected_bind_groups.jai`
- `modules/T_WGPU/reflected_pipeline.jai`
- `modules/T_WGPU/scalar_storage.jai`
- `modules/T_WGPU/storage_buffers.jai`
- `modules/T_WGPU/texture_upload.jai`
- `modules/T_WGPU/uniform_infer.jai`
- `modules/T_WGPU/uniform_layout.jai`
- `modules/T_WGPU/vertex_layout.jai`
- `wasm-project/triangle/jacket.toml`
- `wasm-project/triangle/main.jai` (deleted)
