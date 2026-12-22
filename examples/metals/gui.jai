// Steel material pane for Metals: MicroUI state, widgets, the ordered pointer
// adapter and the two-pass (sphere + overlay) frame. Loaded by both the native
// window and the headless smoke, so both drive the same controls. The pane is
// a retained container re-anchored top-right to the current drawable extent
// before layout (the ogpu-msdftext precedent) and scrolls when height is
// limited. `Metals_Controls` stays authoritative: the pane mirrors it to
// display bytes / persistent float64 slots before each evaluation and writes
// back only channels its widgets changed, so startup and idle frames keep the
// exact upstream floats and add zero Steel writes.
#import "Basic";
#import "Extensions/WebGPU";
Mu :: #import "Microui-Jai";
mui :: #import "Microui_WGPU";

METALS_GUI_PANE_NAME :: "Steel material";
METALS_GUI_PANE_WIDTH :: 272;
METALS_GUI_FONT_SIZE :: 13;

// Decimal places per numeric slot (scratch scale, scratch width, specular,
// shininess, relief), enough to show the 0.005 and 0.0005 steps.
METALS_GUI_DIGITS: [5] s32 = .[0, 3, 2, 0, 4];

Metals_Gui :: struct {
    ctx: *Mu.Context;
    style: *Mu.Style;
    renderer: *mui.Renderer;
    width, height: s32;
    steel_color: Mu.Color;
    scratch_color: Mu.Color;
    numeric: [5] float64;
    pane_rect: Mu.Rect;
    steel_row: mui.Rgba_Slider_Row;
    scratch_row: mui.Rgba_Slider_Row;
    numeric_rects: [5] Mu.Rect;
    label_rects: [7] Mu.Rect;
    rects_valid: bool;
    overlay_passes: s64;
    active_source: support.Pointer_Source;
    active_id: u32;
    active: bool;
    scroll_accum: float;
}

// Creates the context, dark pane style and Microui_WGPU renderer borrowing
// `root`. Creation returns after CPU-side setup: the caller owns the native
// validation scope (push before calling, pop afterwards, release on error).
metals_gui_new :: (gui: *Metals_Gui, root: *tgpu.Root, format: WGPUTextureFormat,
                   controls: *Metals_Controls) -> bool {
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
    metals_gui_apply_style(gui.style);

    ok: bool;
    gui.renderer, ok = mui.create_renderer(root, gui.ctx, format);
    if !ok {
        metals_gui_release(gui);
        return false;
    }

    if !mui.set_font_pixel_size(gui.renderer, METALS_GUI_FONT_SIZE) {
        metals_gui_release(gui);
        return false;
    }

    gui.steel_color = .{ 0, 0, 0, 255 };
    gui.scratch_color = .{ 0, 0, 0, 255 };
    metals_gui_mirror(gui, controls);
    return true;
}

// Releases the renderer before the context it borrowed. Safe twice: every
// field is zeroed, so a second call after an explicit release is a no-op.
metals_gui_release :: (gui: *Metals_Gui) {
    if !gui return;
    mui.release_renderer(gui.renderer);
    free(gui.ctx);
    free(gui.style);
    gui.* = .{};
}

metals_gui_activate :: (gui: *Metals_Gui) -> *Mu.Context {
    prior := context.mu_ctx;
    context.mu_ctx = gui.ctx;
    return prior;
}

// Mirrors the authoritative material values to the display bytes (nearest,
// clamped) and the persistent numeric slots. Alpha stays at the frozen 255.
metals_gui_mirror :: (gui: *Metals_Gui, controls: *Metals_Controls) {
    gui.steel_color.r = metals_gui_byte(controls.values[METALS_BASE_R]);
    gui.steel_color.g = metals_gui_byte(controls.values[METALS_BASE_G]);
    gui.steel_color.b = metals_gui_byte(controls.values[METALS_BASE_B]);
    gui.scratch_color.r = metals_gui_byte(controls.values[METALS_SCRATCH_R]);
    gui.scratch_color.g = metals_gui_byte(controls.values[METALS_SCRATCH_G]);
    gui.scratch_color.b = metals_gui_byte(controls.values[METALS_SCRATCH_B]);
    for index: 0..4 gui.numeric[index] = cast(float64) controls.values[METALS_SCRATCH_SCALE + index];
}

// Writes back only the RGB channels the widget changed this evaluation,
// normalized to 0..1 at the material boundary. Alpha is never applied.
metals_gui_apply_color :: (controls: *Metals_Controls, base: s32,
                           before, after: Mu.Color) {
    before_rgb: [3] u8 = .[before.r, before.g, before.b];
    after_rgb: [3] u8 = .[after.r, after.g, after.b];
    for channel: 0..2 {
        if after_rgb[channel] != before_rgb[channel]
            controls.values[base + channel] = cast(float32) after_rgb[channel] / 255.0;
    }
}

// Evaluates the pane once. The caller keeps the final evaluation's command
// text alive (temporary storage) until mui.frame consumes it.
metals_gui_evaluate :: (gui: *Metals_Gui, controls: *Metals_Controls, width, height: s32) {
    prior := metals_gui_activate(gui);
    defer context.mu_ctx = prior;

    gui.width = width;
    gui.height = height;
    gui.rects_valid = false;

    line := mui.line_height(gui.renderer);
    pane_w := min(METALS_GUI_PANE_WIDTH, max(width - 16, 1));
    pane_x := max(width - pane_w - 8, 0);
    pane_y := min(8, max(height - 1, 0));

    row_h := gui.style.size.y + gui.style.padding * 2;
    color_h := line + 8;
    pane_h := row_h + 2 * color_h + 5 * row_h + gui.style.spacing * 8 + gui.style.padding * 2;

    Mu.begin();
    retained := Mu.get_container(METALS_GUI_PANE_NAME);
    if retained.content_size.y > 0 pane_h = retained.content_size.y + gui.style.padding * 2;
    pane_h = min(pane_h, max(height - 16, 1));
    pane_rect := Mu.Rect.{ pane_x, pane_y, pane_w, pane_h };
    retained.rect = pane_rect;
    gui.pane_rect = pane_rect;

    if Mu.begin_window(METALS_GUI_PANE_NAME, pane_rect, .NOTITLE | .NORESIZE) {
        if Mu.header(METALS_GUI_PANE_NAME, .EXPANDED) {
            gui.rects_valid = true;
            metals_gui_mirror(gui, controls);

            gui.steel_row = metals_gui_color_row(controls, METALS_BASE_R, *gui.steel_color, color_h, "Steel");
            gui.label_rects[0] = gui.steel_row.label_rect;
            gui.scratch_row = metals_gui_color_row(controls, METALS_SCRATCH_R, *gui.scratch_color, color_h, "Scratches");
            gui.label_rects[1] = gui.scratch_row.label_rect;

            for index: 0..4 metals_gui_numeric_row(gui, controls, cast(s32) index);
        }
        gui.pane_rect = Mu.get_current_container().rect;
        Mu.end_window();
    }
    Mu.end();

    if !gui.rects_valid {
        gui.steel_row = .{};
        gui.scratch_row = .{};
        gui.numeric_rects = .{};
        gui.label_rects = .{};
    }
}

metals_gui_color_row :: (controls: *Metals_Controls, base: s32, color: *Mu.Color,
                          height: s32, label: string) -> mui.Rgba_Slider_Row {
    before := color.*;
    row := mui.rgba_sliders(color, height, edit_alpha = false, label = label);
    if row.changed metals_gui_apply_color(controls, base, before, color.*);
    return row;
}

// One labelled numeric row over a persistent float64 slot. Bounds and step
// come from the METALS_CONTROL_* tables; a float32 is written back only when
// the slider (or its number box) changed the slot this evaluation.
metals_gui_numeric_row :: (gui: *Metals_Gui, controls: *Metals_Controls, index: s32) {
    control := METALS_SCRATCH_SCALE + index;
    slot := *gui.numeric[index];
    before := slot.*;

    Mu.layout_row(.[92, -64, -1], 0);
    Mu.label(METALS_CONTROL_NAMES[control]);
    gui.label_rects[2 + index] = context.mu_ctx.last_rect;

    fmt: FormatFloat = .{ trailing_width = METALS_GUI_DIGITS[index], zero_removal = .NO };
    // The pushed label scopes the slider's ID apart from the number box's:
    // sharing one ID would let the number's update clear the slider's focus
    // whenever the press is outside the number rect (the msdf-text pattern).
    Mu.push_id(METALS_CONTROL_NAMES[control].data, METALS_CONTROL_NAMES[control].count);
    Mu.slider(slot, cast(float64) METALS_CONTROL_MIN[control],
              cast(float64) METALS_CONTROL_MAX[control],
              cast(float64) METALS_CONTROL_STEP[control], fmt, .ALIGNCENTER);
    gui.numeric_rects[index] = context.mu_ctx.last_rect;
    Mu.pop_id();
    Mu.number(slot, cast(float64) METALS_CONTROL_STEP[control], fmt, .ALIGNRIGHT);

    slot.* = ifx slot.* == slot.* then clamp(slot.*, cast(float64) METALS_CONTROL_MIN[control],
                                             cast(float64) METALS_CONTROL_MAX[control]) else before;
    if slot.* != before controls.values[control] = cast(float32) slot.*;
}

// Input-only evaluation under its own temporary-storage mark, for the
// pointer adapter (the command text is throwaway here).
metals_gui_evaluate_scratch :: (gui: *Metals_Gui, controls: *Metals_Controls) {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);
    metals_gui_evaluate(gui, controls, gui.width, gui.height);
}

// Clears a held GUI gesture without applying a release position: the
// mouse-up goes to the last known pointer position, then re-evaluates.
metals_gui_clear_gesture :: (gui: *Metals_Gui, controls: *Metals_Controls) {
    if !gui.ctx return;
    prior := metals_gui_activate(gui);
    defer context.mu_ctx = prior;

    if cast(bool) (context.mu_ctx.mouse_down & Mu.Mouse.LEFT) {
        pos := context.mu_ctx.mouse_pos;
        Mu.input_mouseup(cast(s32) pos.x, cast(s32) pos.y, .LEFT);
        metals_gui_evaluate_scratch(gui, controls);
    }
    gui.active = false;
}

// Applies one ordered pointer batch to the pane. The initiating pointer owns
// the gesture through drag and release; other pointers are ignored while it
// is held. Primary mouse or mapped touch presses, hover moves feed MicroUI,
// release applies its endpoint while still held, and wheel over the pane
// scrolls it. Cancel/capture loss clears without a release position.
metals_gui_apply_events :: (gui: *Metals_Gui, controls: *Metals_Controls,
                            events: [] support.Pointer_Event) {
    prior := metals_gui_activate(gui);
    defer context.mu_ctx = prior;

    for event: events {
        x := cast(s32) event.x;
        y := cast(s32) event.y;

        if event.kind == .WHEEL {
            if metals_gui_point_in_rect(gui.pane_rect, x, y)
                metals_gui_feed_scroll(gui, controls, x, y, event.wheel_delta);
            continue;
        }

        primary := event.source == .TOUCH || event.button == 0;
        owned := gui.active && event.source == gui.active_source && event.pointer_id == gui.active_id;

        if event.kind == .DOWN {
            if !primary || gui.active || !metals_gui_point_in_rect(gui.pane_rect, x, y) continue;
            gui.active = true;
            gui.active_source = event.source;
            gui.active_id = event.pointer_id;
            Mu.input_mousemove(x, y);
            metals_gui_evaluate_scratch(gui, controls);
            Mu.input_mousedown(x, y, .LEFT);
            metals_gui_evaluate_scratch(gui, controls);
        } else if event.kind == .MOVE {
            if gui.active && !owned continue;
            if event.source == .TOUCH && !gui.active continue;
            Mu.input_mousemove(x, y);
        } else if event.kind == .UP {
            if !primary || !owned continue;
            Mu.input_mousemove(x, y);
            metals_gui_evaluate_scratch(gui, controls);
            Mu.input_mouseup(x, y, .LEFT);
            metals_gui_evaluate_scratch(gui, controls);
            gui.active = false;
        } else if event.kind == .CANCEL || event.kind == .LOST_CAPTURE {
            if owned metals_gui_clear_gesture(gui, controls);
        }
    }
}

// One frame: evaluate the pane, write the frame uniforms (the cached Steel
// comparison coalesces every pre-frame change into at most one 80-byte
// write), then submit the sphere pass and the overlay pass through one
// drawMany. Empty overlay output keeps the one-pass scene frame. The caller
// records draws/submits/presents; overlay passes are counted here. Exactly
// one of view/canvas is set.
metals_render_frame :: (scene: *Metals_Scene, depth: *Metals_Depth, gui: *Metals_Gui,
                        width, height: s32, time_seconds: float,
                        color_view: WGPUTextureView = null,
                        canvas: *tgpu.Canvas_Context = null) -> tgpu.Draw_Outcome {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    if width <= 0 || height <= 0 return .Skipped;

    target := metals_draw_target(scene, depth, color_view, canvas);
    if !target.state.pipeline.pipeline return .Failed;

    metals_gui_evaluate(gui, *scene.controls, width, height);
    if !write_metals_frame(scene, width, height, time_seconds) return .Failed;

    gui_attachment := target.attachment;
    gui_attachment.load_op = .Load;

    draws: [2] tgpu.Frame_Draw;
    count: s64;
    draws[count] = tgpu.frameDrawIndexed(target, scene.index_count);
    count += 1;

    ui_draw, ui_count, ui_ok := mui.frame(gui.renderer, width, height, gui_attachment);
    if !ui_ok return .Failed;

    if ui_count > 0 {
        draws[count] = tgpu.frameDraw(ui_draw, ui_count);
        count += 1;
    }

    outcome := tgpu.drawMany(array_view(draws, 0, count));
    if outcome == .Drawn && ui_count > 0 gui.overlay_passes += 1;
    return outcome;
}

// Stages the reflected scene bundle and the UI pipeline for `format`
// together under the caller's validation scope and publishes both only after
// validation succeeds; a failed candidate leaves the previous scene and UI
// pipelines drawing (the ui-example pattern).
metals_gui_rebuild_checked :: (instance: WGPUInstance, device: WGPUDevice, root: *tgpu.Root,
                               scene: *Metals_Scene, gui: *Metals_Gui,
                               format: WGPUTextureFormat) -> bool {
    scene.stats.validation_scopes += 1;
    wgpuDevicePushErrorScope(device, .Validation);

    bundle, prepared := stage_metals_pipeline(root, scene, format);

    ui_candidate: mui.Renderer_Pipeline;
    ui_staged := false;
    if prepared ui_candidate, ui_staged = mui.stage_renderer_pipeline(gui.renderer, format);

    error_type, message := webgpu_pop_error_scope(instance, device);
    if error_type != .NoError || !prepared || !ui_staged {
        if prepared {
            tgpu.release(*bundle.groups);
            tgpu.release(*bundle.pipeline);
        }
        mui.release_renderer_pipeline(*ui_candidate);
        if error_type != .NoError log_error("metals: WebGPU % while rebuilding: %", error_type, message);
        return false;
    }

    release_metals_pipeline_state(scene);
    publish_metals_pipeline(scene, bundle);
    mui.publish_renderer_pipeline(gui.renderer, ui_candidate);
    return true;
}

#scope_file

metals_gui_feed_scroll :: (gui: *Metals_Gui, controls: *Metals_Controls, x, y: s32, delta: float) {
    // Browser deltaY sign: positive wheel-down scrolls the pane down. The
    // scratch evaluation after the move establishes the pane as the scroll
    // target (hover root + scrollbar), which input_scroll alone cannot do.
    gui.scroll_accum += delta;
    step := cast(s32) gui.scroll_accum;
    if step == 0 return;
    gui.scroll_accum -= cast(float) step;

    Mu.input_mousemove(x, y);
    metals_gui_evaluate_scratch(gui, controls);
    Mu.input_scroll(0, step);
}

metals_gui_point_in_rect :: (rect: Mu.Rect, x, y: s32) -> bool {
    return x >= rect.x && x < rect.x + rect.w && y >= rect.y && y < rect.y + rect.h;
}

metals_gui_byte :: (value: float32) -> u8 {
    clamped := value;
    if clamped < 0 clamped = 0;
    if clamped > 1 clamped = 1;
    return cast(u8) (clamped * 255.0 + 0.5);
}

metals_gui_apply_style :: (style: *Mu.Style) {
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
