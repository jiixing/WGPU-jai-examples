# Jacket upstream analysis: web target issues

Research for filing issues against `matteopolak/jacket`.

Checked against:

- Jacket `0.47.0` (installed locally)
- Upstream `main` docs and source on GitHub (as of this analysis)

Relevant upstream docs/source:

- `docs/targets/wasm-target.md#web-builds`
- `crates/jacket/src/web/mod.rs`
- `crates/jacket/src/web/page/loader.mjs`
- `crates/jacket/src/web/page/index.html`
- `crates/jai-wasm/js/engine.mjs`
- `crates/jai-wasm/js/webgpu_host.mjs`
- `stdlib/Input/wasm-events.jai`

## Context

`jacket build --target web` already generates a complete site under
`target/out/web/debug/`: the `.wasm` module, `index.html`, `loader.mjs`, and all
JavaScript host modules (`aot_host.mjs`, `wasi_host.mjs`, `wasm_imports.mjs`,
`engine.mjs`, `webgpu_host.mjs`, `webgpu_bindings.generated.mjs`,
`canvas_input.mjs`, `audio_host.mjs`, `websocket_host.mjs`). It also copies the
project's `assets/` folder, or the `assets/` folder beside the entry program, to
the site.

Our `wasm-project/phong-reflection` port initially worked around two issues in
that generated output by overwriting the generated `loader.mjs` and `engine.mjs`
with patched copies from `wasm-project/shared/`. Those workarounds should not
be needed once the upstream issues are fixed.

---

## Issue 1: Browser canvas resize leaves `jai_canvas_size` / `webgpu_canvas_size()` stale

### Summary

After the page canvas resizes, `jai_canvas_size()` continues to return the
canvas dimensions from page load. A WebGPU program using
`webgpu_canvas_size()` / `contextRefreshSize` does not recreate size-dependent
attachments, causing validation errors such as:

```text
WebGPU Validation error: The depth stencil attachment [TextureView of Texture "phong depth"]
size (width: 1280, height: 688) does not match the size of the other attachments' base plane
(width: 900, height: 568).
```

### Upstream code

`crates/jacket/src/web/page/loader.mjs`:

```js
// Keep the canvas's pixels matching its size on screen.
function fit() {
  const scale = window.devicePixelRatio || 1;
  canvas.width = Math.max(1, Math.round(canvas.clientWidth * scale));
  canvas.height = Math.max(1, Math.round(canvas.clientHeight * scale));
}
fit();
new ResizeObserver(fit).observe(canvas);
```

The loader resizes the canvas element, but never updates the generated host's
cached canvas size.

`crates/jai-wasm/js/webgpu_host.mjs`:

```js
let size = { width: canvas?.width ?? 0, height: canvas?.height ?? 0 };

jai_canvas_size: ([w, h]) => {
  dv().setUint32(addr(w, 4), size.width, true);
  dv().setUint32(addr(h, 4), size.height, true);
},
```

`size` only changes in `host.resize(width, height)`, and the loader never calls
`host.resize`.

Additionally, `host.resize` queues an event whose type conflicts with the
stdlib `Input` event ABI:

```js
resize(width, height) {
  size = { width, height };
  events.push({ type: 5, x: width, y: height });
},
```

In `stdlib/Input/wasm-events.jai`:

```jai
CANVAS_QUIT :: 5;
CANVAS_POINTER :: 6;
```

So calling `host.resize()` from the loader would update `size` but would also
queue an event that `Input.update_window_events()` interprets as `QUIT`.

### Reproduction

1. Build a WebGPU example that creates a depth or other size-dependent
   attachment from `webgpu_canvas_size()` / `contextRefreshSize`, such as
   `wasm-project/phong-reflection`.
2. Serve the generated `target/out/web/debug` site.
3. Resize the browser viewport.
4. Observe that the canvas surface texture adopts the new size, while
   `jai_canvas_size()` still returns the original size and the program draws
   with stale attachment dimensions.

### Workaround used in our repo

`wasm-project/shared/loader.mjs` overrides the generated host function after
`createWebGPUHost(...)`:

```js
host.functions.jai_canvas_size = ([widthPtr, heightPtr], memory) => {
  const view = new DataView(memory.buffer);
  view.setUint32(Number(widthPtr), canvas.width, true);
  view.setUint32(Number(heightPtr), canvas.height, true);
};
```

This reports live canvas dimensions without calling `host.resize()` and avoids
the event type collision.

### Suggested upstream fix

Either:

- Make the generated host's `jai_canvas_size` read the live canvas dimensions,
  or
- Have the loader call a size-update method that does not queue a canvas event
  (and avoid using event type `5`, which `Input` treats as `CANVAS_QUIT`).

---

## Issue 2: Asset fetch fails in GitHub Codespaces with `net::ERR_FAILED 302`

### Summary

In a GitHub Codespaces forwarded-port page, `Extensions/Assets.load_asset()`
fails to fetch assets with:

```text
GET https://<codespace>-8082.app.github.dev/assets/phong/teapot.obj
net::ERR_FAILED 302 (Found)
```

The browser console stack points at `engine.mjs` `fetchAsset`:

```text
fetchAsset  @ engine.mjs:204
jai_asset_fetch @ engine.mjs:218
invoke @ aot_host.mjs:99
```

The page, `loader.mjs`, JS modules, and `.wasm` load successfully because their
fetches use default browser credentials/redirect behavior. Only the generated
asset fetch fails.

### Upstream code

`crates/jai-wasm/js/engine.mjs` (upstream `main` at line 202):

```js
const response = await fetch(url, { credentials: "omit", redirect: "error" });
```

The module comment also documents this behavior:

```text
`load_asset(path)` fetches `path` resolved against the `base` URL (a directory),
with no credentials and no redirects, refusing paths that leave it and responses
over `limit` bytes (16 MiB by default).
```

GitHub Codespaces port forwarding requires the browser's same-origin session
cookie for forwarded requests and may respond with a `302` auth redirect.
`credentials: "omit"` suppresses that cookie, and `redirect: "error"` turns the
redirect into a failed fetch.

### Reproduction

1. Build a Jacket web example with an asset loaded through
   `Extensions/Assets.load_asset()`.
2. Run it in a GitHub Codespaces forwarded port, e.g.
   `https://<codespace>-8082.app.github.dev/`.
3. The page and WASM load, but the asset request fails with a `302` and
   `net::ERR_FAILED`.

### Workaround used in our repo

`wasm-project/shared/engine.mjs` changes the asset fetch to:

```js
const response = await fetch(url, {
  credentials: "same-origin",
  redirect: "follow",
});
```

The relative asset base is also resolved explicitly against
`document.baseURI` (falling back to `location.href`):

```js
const page = globalThis.document?.baseURI ?? globalThis.location?.href;
const root = new URL(base, page);
```

This was validated with a local server that requires a session cookie and
returns `302` through an auth endpoint; the OBJ then loaded successfully.

### Suggested upstream fix

Use same-origin credentials and follow redirects for relative same-origin asset
fetches:

```js
const response = await fetch(url, { credentials: "same-origin", redirect: "follow" });
```

If redirect safety is a concern, validate the final response URL or content
after following the redirect rather than rejecting all redirects.

---

## Notes for upstream

- Both issues were reproduced in our `wasm-project/phong-reflection` port.
- The generated `webgpu_host.mjs` and `webgpu_bindings.generated.mjs` remain
  per-example in our repo; we only overwrite the two patched files in practice.
- The other six shared `.mjs` files are unmodified copies of Jacket 0.47.0
  output and can be removed once Jacket itself carries these fixes.
- Jacket’s documented asset staging (`<project>/assets/` or beside the entry
  program) is separate from the Codespaces fetch issue; our example stages
  `examples/assets/phong/teapot.obj` manually because it lives in the shared
  repo asset directory rather than beside `examples/phong-reflection/main.jai`.
