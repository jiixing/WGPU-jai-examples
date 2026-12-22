# Unified post — verification and handoff

- [Plan](../plan/unified-post.md) and [usage](../examples/metals/README.md).
- The existing static Python server occupied port 8082. Left it untouched
  and started Express at http://127.0.0.1:8083. Use
  `npm --prefix wasm-project/metals start` to start it again. The site
  returned 200 and /material.json returned 204 with no-store before saving.
- Use `export PATH=/home/linuxbrew/.linuxbrew/bin:$PATH` here. Jacket 0.47.0
  built the native app with GLX libraries from /tmp/unified-glx as in
  unified-ui-07-final.md. Offscreen smoke passed 139 checks with no leaks,
  including the real Save button, exact byte I/O, invalid paths, round trips
  and rejection of incomplete and invalid settings.
- Jacket web check and wasm-project/metals/build.sh passed. The script
  installs Express and rebuilds the shared Tweakpane bundle.
- `npm --prefix wasm-project/metals test` checks the HTTP routes, rejection
  of bad input, overwrite and the relative POST transport. The host limits
  fetch to same-origin requests including redirects.
- `CHROME_BIN=/tmp/chromium npm --prefix wasm-project/shared test` exercises
  both sites on SwiftShader. The Metals test runs a real Express instance in
  temporary storage, verifies one POST with original float32 channels, reloads
  the saved material and checks a simulated failure and subsequent edits.
- No user preset was created by testing. The live server stores the first
  save in wasm-project/metals/material.json. Native runs from the same
  directory share this file. No hardware GPU or interactive desktop tested.
