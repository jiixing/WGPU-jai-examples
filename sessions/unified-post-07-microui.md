# Unified post — module consolidation

Moved post_json into Microui_WGPU and removed the separate transport
module. Metals imports mui once for the UI and persistence. No file format
or JS host ABI changes. Native and WASM Metals passed Jacket checks.
Next rebuild both UI examples and rerun persistence and interaction tests.
