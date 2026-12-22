# Unified JSON persistence for Metals

## Goal

Expose `Microui_WGPU.post_json(path: string, json: string) -> bool` alongside
Jacket's `Extensions/Assets.load_asset`. Use the same relative path,
`material.json`, for reading and writing. Keep serialization in Jai and
leave Jacket's stdlib and existing GET implementation unchanged.

## Transport

- Validate relative paths using `Assets.asset_path_is_relative`. On native
  builds create missing parents recursively and overwrite the file in the
  working directory with the exact supplied bytes. Return false on failure.
- On WASM check for the synchronous-looking `jai_asset_post_json` import.
  Register it in the shared asset host and the AOT JSPI suspending list.
  Decode the path and copy body bytes before awaiting fetch. Resolve against
  the existing page asset base, reject absolute paths, cross-origin URLs
  and escapes from that base. Send application/json with same-origin
  credentials and follow redirects as in the repository's GET host.
  Return success only for a successful HTTP response. Ignore response bodies.
- Local development only. No bearer token, configuration object or CORS setup.

## Metals

Use Jacket's `Extensions/Json` with a typed settings record containing
`baseColor` and `scratchColor` (three normalized floats each) and the five
numbers `scratchScale`, `scratchWidth`, `specularStrength`, `shininess` and
`normalStrength`. Preserve the authoritative float32 values. Exclude camera,
keyboard selection and UI state.

Initialize interactive controls from defaults, then load once before creating
the Steel uniform and pane. Missing, empty, malformed, incomplete or invalid
data leaves defaults intact. Validate the whole record against the existing
control ranges. Keep smoke scenes independent of user files.

Add a shared Save button after the sliders. Snapshot values on activation,
handle each request once outside widget evaluation and show Saved or Save
failed. Clear feedback when values change. Never save on idle or slider edits.

## Local Express server

Serve the built site from `wasm-project/metals/target/out/web/debug` on
127.0.0.1, port 8083 by default. Route GET and POST /material.json to
`wasm-project/metals/material.json` relative to the server module, outside
the build output. Native launches from that folder share the same file.
Ignore local saves in Git.

Disable GET caching and return 204 before the first save. Limit POST to
16 KiB of application/json, validate the material, and replace the fixed
file atomically using the original bytes. Return 204 only after success.
The last successful save wins. Expose no general filesystem write route.

## Verification

Use Jacket for native and web checks and builds. Test exact writes, nested
parents, overwrite, invalid paths, failure handling and JSON round trips.
Run native smoke checks. Exercise the shared host with failed and successful
requests. Test the real Express server with isolated storage and Chromium,
including first launch, editing, Save, reload, failure feedback and rejection
of invalid writes. Preserve the other examples. Record each stage in
`sessions/unified-post-*.md`.
