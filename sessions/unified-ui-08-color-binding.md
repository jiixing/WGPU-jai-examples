# Unified UI — color binding

Replaced the per-channel web bindings with one Tweakpane color binding
per rgb or rgba call. The existing mui_color ABI carries a byte count of
three or four. Hex snapshots preserve byte values, including optional
alpha, through ordered replay. Native widgets stay unchanged.
Next verify swatches, editing, preset refresh and material writes in Chromium.
