# Handoff: Phong reflection WebAssembly project

## Objective

Add `wasm-project/phong-reflection` as a browser WebAssembly port of
`examples/phong-reflection/` without duplicating the example's Jai sources,
using the shared `wasm-project/shared/` browser host layer.

## What changed

### Cross-platform Phong entry point

- `examples/phong-reflection/main.jai`
  - Guarded native setup under `#if OS != .WASM`.
  - Added `run_browser()` for WASM using the same instance/surface/adapter/device
    setup pattern as the triangle browser port.
  - Factored shared scene setup and per-frame logic into `Phong_Runtime`,
    `phong_runtime_init`, `phong_runtime_shutdown`, and `phong_step_frame`.
  - Shared loop handles pointer/wheel input, resize and depth-target recreation,
    surface-format pipeline rebuild, camera upload, draw, and event draining.
  - Browser loop presents through `webgpu_present` when a frame is skipped,
    suspended, or rebuilding.
  - Preserved the `.Premultiplied` alpha preference.
  - Added explicit error logs for adapter and device creation failures.

- `modules/Example_Support/module.jai`
  - On WASM, loads only the portable modules used by Phong: `pointer.jai`,
    `orbit_camera.jai`, and `obj.jai`.
  - Native targets keep the full existing load list.

- `examples/phong-reflection/README.md`
  - Documented the shared native/browser entry point, browser build/run
    commands, asset staging, and browser input behavior.

### WASM project wrapper

Created `wasm-project/phong-reflection/`:

- `jacket.toml`
  - Jacket `0.47.0`
  - Entry: `../../examples/phong-reflection/main.jai`
  - Import path: `../../modules`
- `index.html`
  - Uses the shared page contract (`#screen`, `#status`, `data-wasm`,
    `./loader.mjs`).
  - Loads `phong-reflection.wasm`.
- `build.sh`
  - Runs `jacket build --target web`.
  - Copies `index.html`.
  - Copies the eight shared non-generated host modules from
    `wasm-project/shared/`.
  - Stages `examples/assets/phong/teapot.obj` as
    `target/out/web/debug/assets/phong/teapot.obj`.

Also added `/wasm-project/phong-reflection/target/` to `.gitignore`.

### Shared browser host fixes

- `wasm-project/shared/loader.mjs`
  - Overrides the generated host's `jai_canvas_size` with the live canvas
    dimensions.
  - Reason: the generated host caches the initial canvas size until
    `host.resize()`, and `host.resize()` also queues an event type that
    stdlib `Input` treats as `CANVAS_QUIT`. Without the override, Phong's
    depth texture stayed at the old size after a page resize and WebGPU
    rejected the depth attachment.
  - Asset base is now computed explicitly from `document.baseURI` and passed as
    a relative page-based URL.

- `wasm-project/shared/engine.mjs`
  - Asset base resolution uses `document.baseURI` (falling back to
    `location.href`), so relative asset paths resolve from the page URL.
  - Asset fetches now use:
    ```js
    fetch(url, { credentials: "same-origin", redirect: "follow" })
    ```
  - Reason: GitHub Codespaces port forwarding authenticates forwarded asset
    requests with the browser's same-origin cookie and may return a `302`.
    The previous `credentials: "omit", redirect: "error"` caused:
    `GET .../assets/phong/teapot.obj net::ERR_FAILED 302 (Found)`.

- `wasm-project/shared/README.md`
  - Documented the live canvas-size override and Codespaces-compatible
    same-origin asset fetches.

## Issues found and fixed

### 1. Depth attachment size mismatch after browser resize

- Symptom:
  `The depth stencil attachment [TextureView of Texture "phong depth"] size
  (width: 1280, height: 688) does not match ... (width: 900, height: 568)`.
- Cause: `webgpu_canvas_size()` read the generated host's cached canvas size,
  which the loader never updated.
- Fix: shared `loader.mjs` overrides `jai_canvas_size` to report live
  `canvas.width`/`canvas.height`.
- Verified by resizing the Hemuli session from `1280x720` to `900x600`; Phong
  recreated its depth target and rendered with no WebGPU errors.

### 2. OBJ fetch fails in GitHub Codespaces with `ERR_FAILED 302`

- Symptom:
  ```text
  GET https://...-8082.app.github.dev/assets/phong/teapot.obj
  net::ERR_FAILED 302 (Found)
  ```
  in `engine.mjs` `fetchAsset`.
- Cause: asset fetch used `credentials: "omit"` and `redirect: "error"`.
  Codespaces port forwarding requires same-origin browser credentials and may
  redirect.
- Fix: shared `engine.mjs` uses `credentials: "same-origin"` and
  `redirect: "follow"`.
- Verified with a local test server that returns `302` to an auth endpoint
  setting a cookie unless the request carries the session cookie; Phong loaded
  the OBJ successfully through that flow.

## Validation

- `./wasm-project/phong-reflection/build.sh` succeeds.
- `jacket check --target web` succeeds with only the pre-existing
  `modules/T_WGPU/draw_binding.jai` unused-parameter warning.
- Output contains `phong-reflection.wasm`, `index.html`, generated
  `webgpu_host.mjs` / `webgpu_bindings.generated.mjs`, the eight shared `.mjs`
  files, and `assets/phong/teapot.obj`.
- Hemuli + SwiftShader validation against the built directory and against
  `http://127.0.0.1:8082/`:
  - No page, GPU, or HTTP errors.
  - Logs report `18960 vertices, 6320 triangles` from
    `assets/phong/teapot.obj`.
  - Surface reports `RGBA8Unorm`, `Fifo`, `Premultiplied`.
  - Screenshot shows the lit teapot over `#1c1c1c` with depth occlusion.
  - Left-drag orbit, middle-drag pan, and wheel zoom all update the frame.
  - Resize to `900x600` works without validation errors.
  - Escape exits cleanly with exit code `0` (`phong: drew N frames`).
- Rebuilt and rechecked the triangle example after the shared loader change;
  it still rendered cleanly.

## Serving

A background `http-server` is running on port `8082` serving:

```sh
http-server wasm-project/phong-reflection/target/out/web/debug \
  -a 0.0.0.0 -p 8082 -c-1 --cors
```

Verified `/`, `/phong-reflection.wasm`, and `/assets/phong/teapot.obj` return
`200 OK` locally.

## Files touched

- `.gitignore`
- `examples/phong-reflection/main.jai`
- `examples/phong-reflection/README.md`
- `modules/Example_Support/module.jai`
- `wasm-project/phong-reflection/build.sh`
- `wasm-project/phong-reflection/index.html`
- `wasm-project/phong-reflection/jacket.toml`
- `wasm-project/shared/README.md`
- `wasm-project/shared/loader.mjs`
- `wasm-project/shared/engine.mjs`

## Notes / remaining work

- Native `jaic -check` for Phong is still blocked by the pre-existing
  `modules/Example_Support/window.jai` private-stdlib import issue documented in
  `sessions/triangle-wasm-project.md`.
- Browser validation used SwiftShader because this container has no hardware
  GPU; real hardware performance is untested.
- Browser input uses stdlib `Input` canvas events through shared
  `canvas_input.mjs`; primary touch/pen follows the primary pointer. Native
  Windows ordered touch/pen capture behavior is unchanged.
- Other examples using the shared host layer should be rebuilt to pick up the
  loader and engine fixes.
