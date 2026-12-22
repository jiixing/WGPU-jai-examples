// The stencil pane: a native MicroUI window anchored top-right, initially
// collapsed like the reference, with stencil/spin/view bound to demo state.
// Rendering goes through the shared Microui_WGPU renderer and is encoded by
// the post-render callback after the scene (and stencil blit, when shown).

#import "Basic";
#import "Extensions/WebGPU";
Mu :: #import "Microui-Jai";
tgpu :: #import "T_WGPU";
mui :: #import "Microui_WGPU";

GUI_PANE_NAME :: "stencil pane";
GUI_PANE_WIDTH :: 260;
GUI_FONT_PIXEL_SIZE :: 13;

VIEW_NAMES: [2] string = .["scene", "stencil buffer"];

// One typed view value drives both the selector label and the frame mode.
Stencil_View_Mode :: enum {
    SCENE;
    STENCIL_BUFFER;
}

Stencil_Params :: struct {
    stencil: bool;
    // Persistent float64 for the draggable slider: Mu.slider hashes the
    // value address into its control ID, and the float32 overload's stack
    // temporary can lose or collide that ID between evaluations.
    spin: float64;
    view: Stencil_View_Mode;
}

Stencil_Gui :: struct {
    ctx: *Mu.Context;
    style: *Mu.Style;
    renderer: *mui.Renderer;
    root: tgpu.Root;
    params: Stencil_Params;
    pane_rect: Mu.Rect;
    popup: *Mu.Container;
    popup_rect: Mu.Rect;
    popup_valid: bool;
    view_rect: Mu.Rect;
    spin_rect: Mu.Rect;
    stencil_rect: Mu.Rect;
}

// Creates the context, dark pane style and Microui_WGPU renderer. Creation
// returns after CPU-side setup: the caller owns the native validation scope.
stencil_gui_init :: (gui: *Stencil_Gui, device: WGPUDevice, format: WGPUTextureFormat) -> bool {
    gui.ctx = New(Mu.Context);
    if !gui.ctx return false;

    gui.style = New(Mu.Style);
    if !gui.style {
        free(gui.ctx);
        gui.ctx = null;
        return false;
    }
    gui.style.* = gui.ctx.style.*;
    gui.style.font = null;
    gui.ctx.style = gui.style;
    stencil_gui_apply_style(gui.style);

    root_ok: bool;
    gui.root, root_ok = tgpu.initFromDevice(device);
    if !root_ok {
        stencil_gui_free(gui);
        return false;
    }

    renderer_ok: bool;
    gui.renderer, renderer_ok = mui.create_renderer(*gui.root, gui.ctx, format);
    if !renderer_ok {
        stencil_gui_free(gui);
        return false;
    }

    if !mui.set_font_pixel_size(gui.renderer, GUI_FONT_PIXEL_SIZE) {
        stencil_gui_free(gui);
        return false;
    }

    gui.params.stencil = true;
    gui.params.spin = 0.3;
    gui.params.view = .SCENE;
    return true;
}

stencil_gui_free :: (gui: *Stencil_Gui) {
    mui.release_renderer(gui.renderer);
    tgpu.destroy(*gui.root);
    free(gui.ctx);
    free(gui.style);
    gui.* = .{};
}

// Stages and publishes a replacement UI pipeline for a new surface format
// under the caller's validation scope; on failure the previous pipeline
// stays live and false is returned.
stencil_gui_rebuild_format :: (gui: *Stencil_Gui, instance: WGPUInstance, device: WGPUDevice,
                               format: WGPUTextureFormat) -> bool {
    wgpuDevicePushErrorScope(device, .Validation);
    candidate, staged := mui.stage_renderer_pipeline(gui.renderer, format);
    error_type, message := webgpu_pop_error_scope(instance, device);
    if error_type != .NoError || !staged {
        if error_type != .NoError log_error("OGPU Stencil: WebGPU % while rebuilding the GUI: %", error_type, message);
        mui.release_renderer_pipeline(*candidate);
        return false;
    }
    mui.publish_renderer_pipeline(gui.renderer, candidate);
    return true;
}

// Evaluates the pane once. The stencil toggle and view apply immediately;
// spin is read by the frame update. The pane rectangle is published on the
// retained container before Microui lays it out, so a resize moves the pane
// (and its hit area) in the same frame. The caller's active MicroUI context
// is restored on every path.
stencil_gui_evaluate :: (demo: *Stencil_Demo) {
    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;

    gui := *demo.gui;
    width := demo.width;
    height := demo.height;

    pane_w := GUI_PANE_WIDTH;
    if width - 16 < pane_w pane_w = max(width - 16, 160);
    pane_x := width - pane_w - 8;
    if pane_x < 8 pane_x = 8;
    pane_y := 8;

    row_h := gui.style.size.y + gui.style.padding * 2;
    // Header plus the three rows; a collapsed pane is then sized to the
    // retained content (the header) on the next evaluation.
    pane_h := 4 * (row_h + gui.style.spacing) + gui.style.padding * 2;

    Mu.begin();
    retained := Mu.get_container(GUI_PANE_NAME);
    if retained.content_size.y > 0 pane_h = retained.content_size.y + gui.style.padding * 2;
    pane_h = min(pane_h, max(height - 16, 1));
    pane_rect := Mu.Rect.{ cast(s32) pane_x, cast(s32) pane_y, cast(s32) pane_w, cast(s32) pane_h };
    retained.rect = pane_rect;

    pane_container: *Mu.Container;
    gui.view_rect = .{};
    if Mu.begin_window(GUI_PANE_NAME, pane_rect, .NOTITLE | .NORESIZE) {
        pane_container = Mu.get_current_container();
        gui.pane_rect = pane_container.rect;

        // No EXPANDED opt: the pane starts collapsed, like the reference.
        if Mu.header("stencil", false, 0) {
            params := *gui.params;

            Mu.layout_row(.[88, -1], 0);
            Mu.label("stencil");
            res := Mu.checkbox("", *params.stencil);
            gui.stencil_rect = context.mu_ctx.last_rect;
            if cast(bool) (res & Mu.Res.CHANGE) stencil_apply_stencil(demo);

            Mu.layout_row(.[88, -1], 0);
            Mu.label("spin");
            fmt: FormatFloat = .{ trailing_width = 2, zero_removal = .NO };
            Mu.slider(*params.spin, 0.0, 2.0, 0.01, fmt, .ALIGNCENTER);
            gui.spin_rect = context.mu_ctx.last_rect;

            stencil_view_row(demo);
        }

        Mu.end_window();
    }
    Mu.end();

    gui.popup = null;
    gui.popup_valid = false;
    gui.popup_rect = .{};
    roots := gui.ctx.root_list;
    for index: 0..roots.idx - 1 {
        container := roots.items[index];
        if container.open == 1 && container != pane_container {
            if !gui.popup_valid {
                gui.popup_rect = container.rect;
                gui.popup = container;
                gui.popup_valid = true;
            } else {
                gui.popup_rect = stencil_gui_rect_union(gui.popup_rect, container.rect);
            }
        }
    }
}

// Input-only evaluation on its own scratch mark, for the pointer adapter.
stencil_gui_evaluate_scratch :: (demo: *Stencil_Demo) {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);
    stencil_gui_evaluate(demo);
}

// Encodes the GUI overlay pass into the frame encoder (load/store), after
// the scene pass and the optional stencil blit.
stencil_gui_overlay :: (demo: *Stencil_Demo, encoder: WGPUCommandEncoder,
                        color_view: WGPUTextureView, width, height: s32) -> bool {
    attachment: tgpu.Color_Attachment;
    attachment.view = color_view;
    attachment.load_op = .Load;

    draw, count, ok := mui.frame(demo.gui.renderer, width, height, attachment);
    if !ok return false;
    if count == 0 return true;

    color: WGPURenderPassColorAttachment;
    color.view = color_view;
    color.loadOp = .Load;
    color.storeOp = .Store;

    pass_desc: WGPURenderPassDescriptor;
    pass_desc.colorAttachmentCount = 1;
    pass_desc.colorAttachments = *color;

    pass := wgpuCommandEncoderBeginRenderPass(encoder, *pass_desc);
    if !pass {
        log_error("OGPU Stencil: could not begin the GUI overlay pass");
        return false;
    }
    defer wgpuRenderPassEncoderRelease(pass);

    drawn := tgpu.drawToPass(pass, draw.state, count);
    wgpuRenderPassEncoderEnd(pass);
    if drawn demo.overlay_passes += 1;
    return drawn;
}

stencil_gui_activate :: (demo: *Stencil_Demo) -> *Mu.Context {
    prior := context.mu_ctx;
    context.mu_ctx = demo.gui.ctx;
    return prior;
}

#scope_module

stencil_view_row :: (demo: *Stencil_Demo) {
    params := *demo.gui.params;
    Mu.layout_row(.[88, -1], 0);
    Mu.label("view");
    selected := cast(s32) params.view;
    changed, trigger := Mu.dropdown("view", VIEW_NAMES, *selected, .{ 0, 0, demo.width, demo.height });
    demo.gui.view_rect = trigger;
    if changed params.view = cast(Stencil_View_Mode) selected;
}

// Popup row pitch and the centre of a row, shared by the native probe and
// the smoke's menu regression.
stencil_gui_popup_row_height :: (demo: *Stencil_Demo) -> s32 {
    style := demo.gui.style;
    return style.size.y + style.padding * 2 + style.spacing;
}

stencil_gui_popup_row_y :: (demo: *Stencil_Demo, row_index: s32) -> s32 {
    style := demo.gui.style;
    return demo.gui.popup_rect.y + style.padding + row_index * stencil_gui_popup_row_height(demo) +
           (style.size.y + style.padding * 2) / 2;
}

stencil_gui_apply_style :: (style: *Mu.Style) {
    style.colors[Mu.Color_Type.TEXT] = .{ 235, 235, 235, 255 };
    style.colors[Mu.Color_Type.BORDER] = .{ 8, 8, 8, 255 };
    style.colors[Mu.Color_Type.WINDOWBG] = .{ 24, 24, 27, 255 };
    style.colors[Mu.Color_Type.TITLEBG] = .{ 18, 18, 20, 255 };
    style.colors[Mu.Color_Type.TITLETEXT] = .{ 235, 235, 235, 255 };
    style.colors[Mu.Color_Type.PANELBG] = .{ 24, 24, 27, 255 };
    // Gray button family: slider thumbs draw with these slots.
    style.colors[Mu.Color_Type.BUTTON] = .{ 105, 105, 110, 255 };
    style.colors[Mu.Color_Type.BUTTONHOVER] = .{ 128, 128, 134, 255 };
    style.colors[Mu.Color_Type.BUTTONFOCUS] = .{ 152, 152, 158, 255 };
    style.colors[Mu.Color_Type.BASE] = .{ 14, 14, 16, 255 };
    style.colors[Mu.Color_Type.BASEHOVER] = .{ 40, 40, 44, 255 };
    style.colors[Mu.Color_Type.BASEFOCUS] = .{ 48, 48, 54, 255 };
    style.colors[Mu.Color_Type.SCROLLBASE] = .{ 30, 30, 34, 255 };
    style.colors[Mu.Color_Type.SCROLLTHUMB] = .{ 168, 168, 174, 255 };
}

stencil_gui_rect_union :: (a, b: Mu.Rect) -> Mu.Rect {
    left := min(a.x, b.x);
    bottom := min(a.y, b.y);
    right := max(a.x + a.w, b.x + b.w);
    top := max(a.y + a.h, b.y + b.h);
    return .{ left, bottom, right - left, top - bottom };
}
