# Unified UI — regression coverage

The new shared panel.test.mjs runs against built WASM in Chromium. Both
sites passed on SwiftShader including a green center pixel and zero Metals
overlays. Fixed button row sizing with border-box. Both native mains linked
with libglx-dev, libglx0 and libglvnd0 extracted under /tmp/unified-glx
and verified against Ubuntu package hashes. No global packages installed.
Triangle built with the shared loader. Updated module and example docs.

Next rerun all changed targets from their build scripts after the final
native-only validation scope change and verify an unflagged page.
