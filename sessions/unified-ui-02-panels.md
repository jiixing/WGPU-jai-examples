# Unified UI — panel backends

Microui_WGPU now loads native renderer sources only outside WASM. Removed
the bitmap path, kept native FreeType, and added panel_native.jai and
panel_wasm.jai. Common names are defined by the selected backend. The web
ABI uses mui_color with channel count and mui_pending for ordered replay.
Native ui-example main passed Jacket check with an existing T_WGPU warning.
The web projects need migration and a host before they can run.
