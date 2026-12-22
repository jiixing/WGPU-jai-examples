# Unified UI — example migration

Both applications use the shared panel controls and compile out overlay
draws and pipeline rebuilds on the web. examples/browser_panel.jai owns
the common browser lifetime. Updated the Metals smoke PNG helper to Jacket's
public encode_image API. Keep native anchored layout after Mu.begin so the
first container allocation has a valid frame.

Native offscreen runs with .build/assets pointing to examples/assets passed
167 UI and 110 Metals checks with no leaks. Both Jacket web builds produced
the expected mui_* imports. Next add the DOM host and package it for both pages.
