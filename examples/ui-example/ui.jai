// MicroUI state, widgets and the ordered input adapter for ui-example.
// Text rendering, atlas and command conversion live in the shared
// Microui_WGPU module (mui); this file keeps the Color window layout, the
// selected color and the press/move/release semantics.
#import "Basic";
#import "Extensions/WebGPU";
Mu :: #import "Microui-Jai";
mui :: #import "Microui_WGPU";

UI_FONT_PIXEL_SIZE :: 14;

Ui_Choice :: enum {
    Red;
    Green;
};

RED_COLOR :: Mu.Color.{ 255, 0, 0, 255 };
GREEN_COLOR :: Mu.Color.{ 0, 255, 0, 255 };

Ui_State :: struct {
    ctx: *Mu.Context;
    style: *Mu.Style;
    renderer: *mui.Renderer;
    choice: Ui_Choice;
    color: Mu.Color;
    slider_rects: [4] Mu.Rect;
    swatch_rect: Mu.Rect;
    red_rect: Mu.Rect;
    green_rect: Mu.Rect;
    window_rect: Mu.Rect;
    rects_valid: bool;
}

ui_new :: (ui: *Ui_State, root: *tgpu.Root, format: WGPUTextureFormat) -> bool {
    ui.ctx = New(Mu.Context);
    if !ui.ctx return false;

    mctx := ui.ctx;

    ui.style = New(Mu.Style);
    if !ui.style {
        free(ui.ctx);
        ui.ctx = null;
        return false;
    }

    ui.style.* = mctx.style.*;
    ui.style.font = null;
    mctx.style = ui.style;

    ok: bool;
    ui.renderer, ok = mui.create_renderer(root, ui.ctx, format);
    if !ok {
        free(ui.style);
        free(ui.ctx);
        ui.style = null;
        ui.ctx = null;
        return false;
    }

    if !mui.set_font_pixel_size(ui.renderer, UI_FONT_PIXEL_SIZE) {
        mui.release_renderer(ui.renderer);
        ui.renderer = null;
        free(ui.style);
        free(ui.ctx);
        ui.style = null;
        ui.ctx = null;
        return false;
    }

    mctx.draw_frame = (rect: Mu.Rect, colorid: Mu.Color_Type) {
        ui_draw_frame(rect, colorid);
    };
    ui_select(ui, .Red);
    return true;
}

ui_release :: (ui: *Ui_State) {
    mui.release_renderer(ui.renderer);
    free(ui.ctx);
    free(ui.style);
    ui.* = .{};
}

ui_draw_frame :: (rect: Mu.Rect, colorid: Mu.Color_Type) {
    Mu.draw_rect(rect, context.mu_ctx.style.colors[colorid]);
}

ui_activate :: (ui: *Ui_State) -> *Mu.Context {
    prior := context.mu_ctx;
    context.mu_ctx = ui.ctx;
    return prior;
}

// Selecting a preset replaces any fine-tuned color: the sliders then show
// the preset, and dragging them edits `color` away from it.
ui_select :: (ui: *Ui_State, choice: Ui_Choice) {
    ui.choice = choice;
    ui.color = RED_COLOR;
    if choice == .Green ui.color = GREEN_COLOR;
}

// Reopens the Color window after its close control hid it. The container
// survives in the context, so the window returns where it was left.
ui_reopen :: (ui: *Ui_State) {
    prior := ui_activate(ui);
    defer context.mu_ctx = prior;

    container := Mu.get_container("Color");
    if container container.open = 1;
}

ui_set_button_colors :: (ui: *Ui_State, base, hover, pressed: Mu.Color) {
    ui.style.colors[Mu.Color_Type.BUTTON] = base;
    ui.style.colors[Mu.Color_Type.BUTTONHOVER] = hover;
    ui.style.colors[Mu.Color_Type.BUTTONFOCUS] = pressed;
}

// Evaluates the Color window once. A press already delivered through the input
// adapter submits here, so the adapter evaluates again after mousedown. The
// window and rows (label, buttons, RGBA sliders) size to the renderer
// font's line box plus the title bar;
// MicroUI owns title-bar dragging and the close control. The caller's active
// MicroUI context is restored on every path.
ui_evaluate :: (ui: *Ui_State) {
    prior := ui_activate(ui);
    defer context.mu_ctx = prior;

    ui.rects_valid = false;
    line := mui.line_height(ui.renderer);

    Mu.begin();
    if Mu.begin_window("Color", .{ 12, 12, 264, line * 2 + 76 + (line + 8) + ui.style.title_height },
                       .NORESIZE | .NOSCROLL) {
        ui.window_rect = Mu.get_current_container().rect;

        Mu.layout_row(.[-1], line + 8);
        Mu.label("Color");

        Mu.layout_row(.[112, 112], line + 20);

        ui_set_button_colors(ui,
                             .{ 200, 30, 30, 255 }, .{ 230, 60, 60, 255 }, .{ 150, 20, 20, 255 });
        red_result := Mu.button("Red");
        ui.red_rect = context.mu_ctx.last_rect;
        if cast(bool) (red_result & Mu.Res.SUBMIT) ui_select(ui, .Red);

        ui_set_button_colors(ui,
                             .{ 30, 170, 30, 255 }, .{ 60, 200, 60, 255 }, .{ 20, 120, 20, 255 });
        green_result := Mu.button("Green");
        ui.green_rect = context.mu_ctx.last_rect;
        ui.rects_valid = true;
        if cast(bool) (green_result & Mu.Res.SUBMIT) ui_select(ui, .Green);

        // RGBA sliders bound to the selected color: clicking a preset above
        // resets them to it, dragging fine-tunes the circle color in place.
        row := mui.rgba_sliders(*ui.color, line + 8);
        ui.slider_rects = row.channel_rects;
        ui.swatch_rect = row.swatch_rect;

        Mu.end_window();
    }
    Mu.end();
}

// Evaluates only to drive input state (hover root, focus, submit). The
// command list and its copied label strings are throwaway, so the
// evaluation gets its own scratch mark, rewound on exit.
ui_evaluate_scratch :: (ui: *Ui_State) {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);
    ui_evaluate(ui);
}

// Applies one ordered pointer batch. On primary down the window is first evaluated
// at the press location to establish the MicroUI hover root, then the mousedown is
// delivered and the UI evaluated again so the pressed button can focus and submit
// even for a down/up pair inside a single batch (Mu.end clears mouse_pressed, so
// the establishing evaluation must precede the mousedown). The render evaluation
// picks up the latest move. Primary up applies the endpoint while the control is
// still held, which also handles move and up arriving between renders.
ui_apply_events :: (ui: *Ui_State, events: [] support.Pointer_Event) {
    prior := ui_activate(ui);
    defer context.mu_ctx = prior;

    for event: events {
        x := cast(s32) event.x;
        y := cast(s32) event.y;

        if event.kind == .DOWN {
            if event.button != 0 continue;
            Mu.input_mousemove(x, y);
            ui_evaluate_scratch(ui);
            Mu.input_mousedown(x, y, .LEFT);
            ui_evaluate_scratch(ui);
        } else if event.kind == .MOVE {
            Mu.input_mousemove(x, y);
        } else if event.kind == .UP {
            if event.button != 0 continue;
            if cast(bool) (context.mu_ctx.mouse_down & Mu.Mouse.LEFT) {
                Mu.input_mousemove(x, y);
                ui_evaluate_scratch(ui);
            }
            Mu.input_mouseup(x, y, .LEFT);
            ui_evaluate_scratch(ui);
        } else if event.kind == .CANCEL || event.kind == .LOST_CAPTURE {
            Mu.input_mouseup(x, y, .LEFT);
            ui_evaluate_scratch(ui);
        }
    }
}
