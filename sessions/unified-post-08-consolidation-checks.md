# Unified post — consolidated API verification

Metals now calls mui.post_json from Microui_WGPU. Native Metals linked
with the local GLX setup. Offscreen Metals and UI passed 139 and 167
checks respectively with no leaks. Both web builds, two server tests,
and both Chromium smoke tests passed, including Save and reload.
