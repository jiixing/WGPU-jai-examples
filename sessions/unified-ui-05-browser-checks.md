# Unified UI — browser checks

Both examples ran on Chromium with JSPI using SwiftShader. Generic headless
flags produced blank WebGPU screenshots despite functioning controls. Enable
Vulkan and pass --use-angle=vulkan --use-vulkan=swiftshader
--disable-vulkan-surface --enable-unsafe-webgpu for this environment.
Observed a green circle after a click, shortcut updates, alpha and queued
preset edits, Metals numeric and RGB persistence across collapse, resize,
close/reopen and successful exit. Metals recorded two writes for two edits
and zero overlay passes.

Both native mains passed Jacket checks. OGPU MSDF text and stencil fail the
same checks with HEAD's renderer in a separate temporary import directory.
Their dropdown signatures mismatch Microui-Jai 7e84f70 and smoke code uses
outdated Json_Error/encode_png APIs. Leave those examples unchanged.
Next add repeatable browser coverage, adjust row layout, and refresh docs.
