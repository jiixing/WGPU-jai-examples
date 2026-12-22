// The msdf-text pane: a native MicroUI window anchored top-right, matching
// the reference tweakpane layout (top-level disclosure, split/playback
// folders expanded, look collapsed), bound to the demo params. Rendering
// goes through the shared Microui_WGPU renderer and is encoded by the
// post-render callback into the OGPU frame's encoder.

#import "Basic";
#import "Extensions/WebGPU";
Mu :: #import "Microui-Jai";
tgpu :: #import "T_WGPU";
mui :: #import "Microui_WGPU";

GUI_PANE_NAME :: "msdf-text pane";
GUI_PANE_WIDTH :: 272;
GUI_FONT_PIXEL_SIZE :: 13;
GUI_TEXT_CAPACITY :: 256;

SPLIT_NAMES: [3] string = .["chars", "words", "lines"];
MASK_NAMES: [4] string = .["none", "chars", "words", "lines"];
ORDER_NAMES: [5] string = .["start", "end", "center", "edges", "random"];

EASE_NAMES: [11] string = .[
    "expo.out", "power2.out", "power3.out", "power4.out", "power3.inOut",
    "expo.inOut", "back.out", "elastic.out", "sine.out", "circ.out", "linear",
];

// WGSL ease ids in EASE_NAMES display order.
EASE_IDS: [11] u32 = .[5, 2, 3, 4, 9, 10, 6, 11, 7, 8, 0];

Msdf_Params :: struct {
    wireframe: bool;
    preset_index: s32;
    split_index: s32;
    mask_index: s32;
    order_index: s32;
    ease_index: s32;
    duration: float64;
    stagger: float64;
    scrub: float64;
    outline: float64;
    text_buf: [GUI_TEXT_CAPACITY] u8;
    text_len: int;
}

Msdf_Gui :: struct {
    ctx: *Mu.Context;
    style: *Mu.Style;
    renderer: *mui.Renderer;
    root: tgpu.Root;
    params: Msdf_Params;
    preset_names: [TEXT_PRESETS.count] string;
    committed_text: [GUI_TEXT_CAPACITY] u8;
    committed_len: int;
    text_focused: bool;
    pane_rect: Mu.Rect;
    popup_rect: Mu.Rect;
    popup: *Mu.Container;
    duration_rect: Mu.Rect;
    stagger_rect: Mu.Rect;
    scrub_rect: Mu.Rect;
    outline_rect: Mu.Rect;
    progress_rect: Mu.Rect;
    text_rect: Mu.Rect;
    play_rect: Mu.Rect;
    look_rect: Mu.Rect;
    split_rect: Mu.Rect;
    mask_rect: Mu.Rect;
}

// Creates the context, dark pane style and Microui_WGPU renderer. Creation
// returns after CPU-side setup: the caller owns the native validation scope
// (push before calling, pop afterwards, fail when it reports an error).
msdf_gui_init :: (gui: *Msdf_Gui, device: WGPUDevice, format: WGPUTextureFormat) -> bool {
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
    msdf_gui_apply_style(gui.style);

    root_ok: bool;
    gui.root, root_ok = tgpu.initFromDevice(device);
    if !root_ok {
        msdf_gui_free(gui);
        return false;
    }

    renderer_ok: bool;
    gui.renderer, renderer_ok = mui.create_renderer(*gui.root, gui.ctx, format);
    if !renderer_ok {
        msdf_gui_free(gui);
        return false;
    }

    if !mui.set_font_pixel_size(gui.renderer, GUI_FONT_PIXEL_SIZE) {
        msdf_gui_free(gui);
        return false;
    }

    msdf_gui_init_params(*gui.params);
    for preset, index: TEXT_PRESETS gui.preset_names[index] = preset.name;
    gui.committed_text = gui.params.text_buf;
    gui.committed_len = gui.params.text_len;
    return true;
}

msdf_gui_free :: (gui: *Msdf_Gui) {
    mui.release_renderer(gui.renderer);
    tgpu.destroy(*gui.root);
    free(gui.ctx);
    free(gui.style);
    gui.* = .{};
}

// Stages and publishes a replacement UI pipeline for a new surface format
// under the caller's validation scope; on any failure the previous pipeline
// stays live and false is returned.
msdf_gui_rebuild_format :: (gui: *Msdf_Gui, instance: WGPUInstance, device: WGPUDevice,
                            format: WGPUTextureFormat) -> bool {
    wgpuDevicePushErrorScope(device, .Validation);
    candidate, staged := mui.stage_renderer_pipeline(gui.renderer, format);
    error_type, message := webgpu_pop_error_scope(instance, device);
    if error_type != .NoError || !staged {
        if error_type != .NoError log_error("OGPU MSDFText: WebGPU % while rebuilding the GUI: %", error_type, message);
        mui.release_renderer_pipeline(*candidate);
        return false;
    }
    mui.publish_renderer_pipeline(gui.renderer, candidate);
    return true;
}

// Replays the reveal from the preset defaults currently in the params:
// split/mask/order/ease/duration/stagger overrides over the preset's from
// state (the upstream animate(preset, params).play()).
demo_replay :: (demo: *Msdf_Demo) {
    params := *demo.gui.params;
    preset := *TEXT_PRESETS[params.preset_index];
    text_apply_preset(*demo.text, preset,
                      cast(u32) params.split_index, cast(u32) params.mask_index,
                      cast(u32) params.order_index, EASE_IDS[params.ease_index],
                      cast(float) params.duration, cast(float) params.stagger);
    text_play(*demo.text);
}

msdf_gui_activate :: (demo: *Msdf_Demo) -> *Mu.Context {
    prior := context.mu_ctx;
    context.mu_ctx = demo.gui.ctx;
    return prior;
}

// Evaluates the pane once. Actions (preset changes, slider drags, buttons,
// text submit) apply immediately; the frame's uniform upload in
// msdf_demo_update picks the result up. The caller's active MicroUI
// context is restored on every path.
msdf_gui_evaluate :: (demo: *Msdf_Demo, playhead: *Text_Playhead = null, delta: float = 0) {
    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;

    gui := *demo.gui;
    line := mui.line_height(gui.renderer);
    width := demo.width;
    height := demo.height;

    pane_w := min(GUI_PANE_WIDTH, max(width - 16, 1));
    pane_x := max(width - pane_w - 8, 0);
    pane_y := min(8, max(height - 1, 0));

    row_h := gui.style.size.y + gui.style.padding * 2;
    pane_h := 19 * (row_h + gui.style.spacing) + gui.style.padding * 2 + line;

    Mu.begin();
    retained := Mu.get_container(GUI_PANE_NAME);
    if retained.content_size.y > 0 pane_h = retained.content_size.y + gui.style.padding * 2;
    pane_h = min(pane_h, max(height - 16, 1));
    pane_rect := Mu.Rect.{ cast(s32) pane_x, cast(s32) pane_y, cast(s32) pane_w, cast(s32) pane_h };
    retained.rect = pane_rect;
    pane_container: *Mu.Container;
    gui.progress_rect = .{};
    gui.text_rect = .{};
    text_was_focused := gui.text_focused;
    gui.text_focused = false;
    if Mu.begin_window(GUI_PANE_NAME, pane_rect, .NOTITLE | .NORESIZE) {
        pane_container = Mu.get_current_container();
        gui.pane_rect = pane_container.rect;

        if Mu.header("msdf-text", .EXPANDED) {
            gui_wireframe_row(demo);
            gui_preset_row(demo);
            gui_split_folder(demo);
            gui_playback_folder(demo);
            gui_look_folder(demo);
        }

    }
    if text_was_focused && !gui.text_focused {
        params := *gui.params;
        demo_text_submit(demo, .{data = params.text_buf.data, count = params.text_len});
    }
    if playhead {
        text := *demo.text;
        playhead.* = .{text.time, text.direction, text.just_started};
        if text.just_started text.just_started = false;
        else text_advance(text, max(delta, 0));
    }
    if pane_container {
        if gui.progress_rect.w > 0 {
            progress_fmt: FormatFloat = .{ trailing_width = 3, zero_removal = .NO };
            progress_fmt.value = cast(float64) text_progress(*demo.text);
            Mu.draw_control_text(tprint("%", progress_fmt), gui.progress_rect, .TEXT, 0);
        }
        Mu.end_window();
    }
    Mu.end();

    gui.popup = null;
    gui.popup_rect = .{};
    roots := gui.ctx.root_list;
    for index: 0..roots.idx - 1 {
        container := roots.items[index];
        if container.open == 1 && container != pane_container {
            if !gui.popup {
                gui.popup_rect = container.rect;
                gui.popup = container;
            } else {
                gui.popup_rect = gui_rect_union(gui.popup_rect, container.rect);
            }
        }
    }
}

// Input-only evaluation on its own scratch mark, for the pointer adapter.
msdf_gui_evaluate_scratch :: (demo: *Msdf_Demo) {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);
    msdf_gui_evaluate(demo);
}

// Post-render callback for the OGPU frame: converts the evaluated commands
// and encodes the overlay pass (load/store) on the frame encoder.
msdf_gui_post_render :: (encoder: WGPUCommandEncoder, color_view: WGPUTextureView,
                         width, height: s32, userdata: *void) -> bool {
    demo := cast(*Msdf_Demo) userdata;
    if !demo return false;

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
        log_error("OGPU MSDFText: could not begin the GUI overlay pass");
        return false;
    }
    defer wgpuRenderPassEncoderRelease(pass);

    drawn := tgpu.drawToPass(pass, draw.state, count);
    wgpuRenderPassEncoderEnd(pass);
    if drawn demo.overlay_passes += 1;
    return drawn;
}

#scope_module

msdf_gui_apply_style :: (style: *Mu.Style) {
    style.colors[Mu.Color_Type.TEXT] = .{ 235, 235, 235, 255 };
    style.colors[Mu.Color_Type.BORDER] = .{ 8, 8, 8, 255 };
    style.colors[Mu.Color_Type.WINDOWBG] = .{ 24, 24, 27, 255 };
    style.colors[Mu.Color_Type.TITLEBG] = .{ 18, 18, 20, 255 };
    style.colors[Mu.Color_Type.TITLETEXT] = .{ 235, 235, 235, 255 };
    style.colors[Mu.Color_Type.PANELBG] = .{ 24, 24, 27, 255 };
    // Gray button family: Mu.slider draws its thumb with these slots, so
    // they stay mid-gray against the dark trough or the thumb vanishes.
    style.colors[Mu.Color_Type.BUTTON] = .{ 105, 105, 110, 255 };
    style.colors[Mu.Color_Type.BUTTONHOVER] = .{ 128, 128, 134, 255 };
    style.colors[Mu.Color_Type.BUTTONFOCUS] = .{ 152, 152, 158, 255 };
    style.colors[Mu.Color_Type.BASE] = .{ 14, 14, 16, 255 };
    style.colors[Mu.Color_Type.BASEHOVER] = .{ 40, 40, 44, 255 };
    style.colors[Mu.Color_Type.BASEFOCUS] = .{ 48, 48, 54, 255 };
    style.colors[Mu.Color_Type.SCROLLBASE] = .{ 30, 30, 34, 255 };
    style.colors[Mu.Color_Type.SCROLLTHUMB] = .{ 72, 72, 78, 255 };
}

msdf_gui_init_params :: (params: *Msdf_Params) {
    params.preset_index = 0;
    params.split_index = 2;
    params.mask_index = 3;
    params.order_index = 0;
    params.ease_index = 0;
    params.duration = 1.1;
    params.stagger = 0.12;
    text := "don't panic";
    for byte, index: text params.text_buf[index] = byte;
    params.text_len = cast(int) text.count;
}

gui_rect_union :: (a, b: Mu.Rect) -> Mu.Rect {
    left := min(a.x, b.x);
    bottom := min(a.y, b.y);
    right := max(a.x + a.w, b.x + b.w);
    top := max(a.y + a.h, b.y + b.h);
    return .{ left, bottom, right - left, top - bottom };
}

// One labelled dropdown row. Returns true when the selection changed.
gui_choice_row :: (demo: *Msdf_Demo, label: string, names: [] string, selected: *s32,
                   control: *Mu.Rect = null) -> bool {
    Mu.layout_row(.[88, -1], 0);
    Mu.label(label);
    changed, trigger := Mu.dropdown(label, names, selected, .{ 0, 0, demo.width, demo.height });
    if control control.* = trigger;
    return changed;
}

gui_slider_row :: (label: string, value: *float64,
                   low, high, step: float64, digits: s32, track: *Mu.Rect) -> bool {
    before := value.*;
    Mu.layout_row(.[64, -57, -1], 0);
    Mu.label(label);
    fmt: FormatFloat = .{ trailing_width = digits, zero_removal = .NO };
    Mu.push_id(label.data, label.count);
    Mu.slider(value, low, high, step, fmt, .ALIGNCENTER);
    track.* = context.mu_ctx.last_rect;
    Mu.pop_id();
    Mu.number(value, step, fmt, .ALIGNRIGHT);
    value.* = ifx value.* == value.* then clamp(value.*, low, high) else before;
    return before != value.*;
}

gui_wireframe_row :: (demo: *Msdf_Demo) {
    params := *demo.gui.params;
    Mu.layout_row(.[88, -1], 0);
    Mu.label("wireframe");
    res := Mu.checkbox("", *params.wireframe);
    if cast(bool) (res & Mu.Res.CHANGE) {
        demo.text.values.uWireframe = ifx params.wireframe then 1.0 else 0.0;
    }
}

gui_preset_row :: (demo: *Msdf_Demo) {
    params := *demo.gui.params;
    if gui_choice_row(demo, "preset", demo.gui.preset_names, *params.preset_index) {
        preset := *TEXT_PRESETS[params.preset_index];
        params.split_index = cast(s32) preset.split;
        params.mask_index = cast(s32) preset.mask;
        params.order_index = cast(s32) preset.order;
        params.ease_index = gui_ease_index(preset.ease);
        params.duration = cast(float64) preset.duration;
        params.stagger = cast(float64) preset.stagger;
        demo_replay(demo);
    }
}

gui_split_folder :: (demo: *Msdf_Demo) {
    if !Mu.header("split", .EXPANDED) return;
    params := *demo.gui.params;

    changed := false;
    changed |= gui_choice_row(demo, "split", SPLIT_NAMES, *params.split_index, *demo.gui.split_rect);
    changed |= gui_choice_row(demo, "mask", MASK_NAMES, *params.mask_index, *demo.gui.mask_rect);
    changed |= gui_choice_row(demo, "order", ORDER_NAMES, *params.order_index);
    changed |= gui_choice_row(demo, "ease", EASE_NAMES, *params.ease_index);
    if changed demo_replay(demo);

    if gui_slider_row("duration", *params.duration, 0.1, 3.0, 0.05, 2, *demo.gui.duration_rect) {
        demo_replay(demo);
    }
    if gui_slider_row("stagger", *params.stagger, 0.0, 0.3, 0.002, 3, *demo.gui.stagger_rect) {
        demo_replay(demo);
    }
}

gui_playback_folder :: (demo: *Msdf_Demo) {
    if !Mu.header("playback", .EXPANDED) return;
    text := *demo.text;

    Mu.layout_row(.[-1], 0);
    if Mu.button("play") text_play(text);
    demo.gui.play_rect = context.mu_ctx.last_rect;
    Mu.layout_row(.[-1], 0);
    if Mu.button("reverse") text_reverse(text);
    Mu.layout_row(.[-1], 0);
    if Mu.button("replay") demo_replay(demo);

    params := *demo.gui.params;
    if gui_slider_row("scrub", *params.scrub, 0.0, 1.0, 0.001, 3, *demo.gui.scrub_rect) {
        text_stop(text);
        text_seek(text, cast(float) params.scrub * text.total_duration);
    }
    Mu.layout_row(.[88, -1], 0);
    Mu.label("progress");
    demo.gui.progress_rect = Mu.layout_next();
}

gui_look_folder :: (demo: *Msdf_Demo) {
    // No EXPANDED opt: the folder starts collapsed, like the reference.
    expanded := Mu.header("look", false, 0);
    demo.gui.look_rect = context.mu_ctx.last_rect;
    if (expanded & Mu.Res.ACTIVE) == 0 return;
    params := *demo.gui.params;

    if gui_slider_row("outline", *params.outline, 0.0, 0.12, 0.002, 3, *demo.gui.outline_rect) {
        demo.text.values.uOutline = cast(float) params.outline;
    }

    Mu.layout_row(.[88, -1], 0);
    Mu.label("text");
    Mu.textbox(params.text_buf, *params.text_len);
    demo.gui.text_focused = context.mu_ctx.last_id == context.mu_ctx.focus;
    demo.gui.text_rect = context.mu_ctx.last_rect;
}

// Applies a submitted text edit: literal "\n" pairs become line breaks,
// the layout rebuilds, and the reveal replays.
demo_text_submit :: (demo: *Msdf_Demo, edited: string) {
    converted: [..] u8;
    defer array_free(converted);
    index: s64;
    while index < cast(s64) edited.count {
        if edited[index] == #char "\\" && index + 1 < cast(s64) edited.count &&
           edited[index + 1] == #char "n" {
            array_add(*converted, cast(u8) #char "\n");
            index += 2;
        } else {
            array_add(*converted, edited[index]);
            index += 1;
        }
    }

    gui := *demo.gui;
    builds := demo.text.geometry_builds;
    if text_set_text(demo, cast(string) converted) {
        gui.committed_text = gui.params.text_buf;
        gui.committed_len = gui.params.text_len;
        if builds != demo.text.geometry_builds demo_replay(demo);
    } else {
        gui.params.text_buf = gui.committed_text;
        gui.params.text_len = gui.committed_len;
    }
}

gui_ease_index :: (ease_id: u32) -> s32 {
    for id, index: EASE_IDS {
        if id == ease_id return cast(s32) index;
    }
    return 0;
}
