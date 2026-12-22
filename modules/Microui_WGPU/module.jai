// A shared WebGPU renderer for Microui-Jai command lists, with Noto Sans
// Regular embedded at compile time (fonts/NotoSans-Regular.ttf, SIL OFL 1.1;
// see fonts/OFL.txt). The renderer borrows a T_WGPU root and a caller-owned
// stable Mu.Context, binds its font metrics to the app's Mu.Style, and turns
// one finished command list into a single load/store UI pass over the
// caller's frame. Keep one Renderer per UI (the style font points at its
// Font state) and release it before the context it borrowed.
//
// Usage sketch (see the ui-example for the full frame):
//
//     mui :: #import "Microui_WGPU";
//     // caller-owned .Validation scope: pop, then release on error (see README)
//     renderer, ok := mui.create_renderer(root, ctx, format);
//     // ... Mu.begin/begin_window/buttons/Mu.end on ctx ...
//     draw, count, ok := mui.frame(renderer, width, height, attachment);
//     // rebuild on format change: stage, validate, publish (see README)
//     mui.release_renderer(renderer);
#load "font_atlas.jai";
#load "font.jai";
#load "renderer.jai";
#load "commands.jai";
#load "widgets.jai";
