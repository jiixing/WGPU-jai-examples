# Unified UI — color picker verification

Rebundled the shared host into both existing browser outputs and ran
`CHROME_BIN=/tmp/chromium npm --prefix wasm-project/shared test`.
Both passed. The UI test opens the inline picker, clicks the color surface,
checks the rendered circle pixel changes, and edits eight-digit hex.
Metals keeps two RGB pickers and five numeric controls, persists edits
across collapse, and recorded two material writes for two edits.
Updated the plan and documentation. Native rendering and the Jai ABI are
unchanged. The picker adds its own canvas, so focus the scene via #screen.
