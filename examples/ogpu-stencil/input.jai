// Ordered native pointer events routed between the GUI pane and the orbit
// camera. A gesture is owned at press time: presses starting in the pane
// (or its open dropdown) go to MicroUI until release or capture loss,
// everything else drives the shared Orbit mapping (primary drag orbits,
// Shift + primary or middle drag pans, wheel dollies). Wheel over the pane
// scrolls it instead. A real release delivers its position while the press
// is still held; focus/capture loss clears the held state without
// applying a release position.

#import "Basic";

Stencil_Input_Owner :: enum {
    NONE;
    CAMERA;
    GUI
}

Stencil_Input :: struct {
    native_drag: pointer_support.Pointer_Drag = .{ allowed_buttons = 5 };
    drag: pointer_support.Pointer_Drag;
    button: u32;
    events: [..] pointer_support.Pointer_Event;
    owner: Stencil_Input_Owner;
    scroll_accum: float;
}

stencil_input_pointer_event :: (demo: *Stencil_Demo, input: *Stencil_Input,
                                event: pointer_support.Pointer_Event, height: float,
                                valid_extent: bool) {
    if event.kind == .WHEEL {
        x := cast(s32) event.x;
        y := cast(s32) event.y;
        if stencil_input_over_gui(demo, x, y) {
            stencil_input_feed_scroll(demo, input, x, y, event.wheel_delta);
        } else if valid_extent && (input.owner == .NONE ||
                                    (input.owner == .CAMERA && input.button == pointer_support.POINTER_LEFT)) {
            ogpu.dolly_orbit(*demo.orbit, event.wheel_delta);
        }
        return;
    }

    if event.kind == .DOWN {
        if input.owner != .NONE return;

        primary := event.source == .TOUCH || event.button == 0;
        if !primary && event.button != 1 return;

        x := cast(s32) event.x;
        y := cast(s32) event.y;
        if stencil_input_over_gui(demo, x, y) {
            if !primary return;
            input.owner = .GUI;
            input.button = pointer_support.POINTER_LEFT;
            pointer_support.pointer_event_delta(*input.drag, event);
            stencil_gui_feed_down(demo, x, y);
            return;
        }

        // A primary press outside dismisses the open menu before the camera
        // gesture starts, so the release never completes a menu click.
        if primary && demo.gui.popup_valid {
            prior := stencil_gui_activate(demo);
            Mu.set_focus(0);
            if demo.gui.popup demo.gui.popup.open = 0;
            stencil_gui_evaluate_scratch(demo);
            context.mu_ctx = prior;
        }

        input.owner = .CAMERA;
        input.button = ifx primary then pointer_support.POINTER_LEFT else pointer_support.POINTER_MIDDLE;
        pointer_support.pointer_event_delta(*input.drag, event);
        return;
    }

    if input.owner == .NONE {
        // Idle motion keeps hover state live for the pane and its popup.
        if event.kind == .MOVE && event.source == .MOUSE
            stencil_gui_feed_move(demo, cast(s32) event.x, cast(s32) event.y);
        return;
    }

    // Only the pointer that initiated the gesture may continue it.
    if input.drag.source != event.source || input.drag.pointer_id != event.pointer_id return;

    if event.kind == .MOVE {
        dx, dy, moved := pointer_support.pointer_event_delta(*input.drag, event);
        if input.owner == .GUI {
            stencil_gui_feed_move(demo, cast(s32) event.x, cast(s32) event.y);
            return;
        }
        if !moved || !valid_extent return;

        if input.button == pointer_support.POINTER_LEFT {
            if event.shift ogpu.pan_orbit(*demo.orbit, dx, dy, height);
            else ogpu.rotate_orbit(*demo.orbit, dx, dy, height);
        } else if input.button == pointer_support.POINTER_MIDDLE {
            ogpu.pan_orbit(*demo.orbit, dx, dy, height);
        }
        return;
    }

    if event.kind == .UP {
        if event.source == .MOUSE && event.button != stencil_button_index(input.button) return;
        if input.owner == .GUI stencil_gui_feed_up(demo, cast(s32) event.x, cast(s32) event.y);
        pointer_support.pointer_drag_clear(*input.drag);
        input.button = 0;
        input.owner = .NONE;
        return;
    }

    // CANCEL / LOST_CAPTURE: clear the held state without applying the
    // event's position as a release.
    if input.owner == .GUI stencil_gui_feed_cancel(demo);
    pointer_support.pointer_drag_clear(*input.drag);
    input.button = 0;
    input.owner = .NONE;
}

stencil_input_clear_gesture :: (input: *Stencil_Input) {
    pointer_support.pointer_drag_clear(*input.drag);
    input.button = 0;
    input.owner = .NONE;
}

// Pointer feeds into MicroUI, mirroring the pane adapters: establish
// hover/focus with a scratch evaluation before and after the press, resolve
// a popup that overlaps another control, and deliver release coordinates
// while a dragged slider still has focus.
stencil_gui_feed_down :: (demo: *Stencil_Demo, x, y: s32) {
    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    stencil_gui_evaluate_scratch(demo);
    if demo.gui.ctx.next_hover_root != demo.gui.ctx.hover_root stencil_gui_evaluate_scratch(demo);
    Mu.input_mousedown(x, y, .LEFT);
    stencil_gui_evaluate_scratch(demo);
}

stencil_gui_feed_move :: (demo: *Stencil_Demo, x, y: s32) {
    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
}

stencil_gui_feed_up :: (demo: *Stencil_Demo, x, y: s32) {
    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    stencil_gui_evaluate_scratch(demo);
    Mu.input_mouseup(x, y, .LEFT);
    stencil_gui_evaluate_scratch(demo);
}

// Capture/focus loss: release at the last known position, no move applied.
stencil_gui_feed_cancel :: (demo: *Stencil_Demo) {
    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;
    pos := demo.gui.ctx.mouse_pos;
    Mu.input_mouseup(pos.x, pos.y, .LEFT);
    stencil_gui_evaluate_scratch(demo);
}

#scope_file

pointer_support :: #import "Example_Support";

stencil_button_index :: (button: u32) -> u32 {
    if button == pointer_support.POINTER_MIDDLE return 1;
    return 0;
}

stencil_input_over_gui :: (demo: *Stencil_Demo, x, y: s32) -> bool {
    if stencil_point_in_rect(demo.gui.pane_rect, x, y) return true;
    if demo.gui.popup_valid && stencil_point_in_rect(demo.gui.popup_rect, x, y) return true;
    return false;
}

stencil_point_in_rect :: (rect: Mu.Rect, x, y: s32) -> bool {
    return x >= rect.x && x < rect.x + rect.w && y >= rect.y && y < rect.y + rect.h;
}

stencil_input_feed_scroll :: (demo: *Stencil_Demo, input: *Stencil_Input, x, y: s32, delta: float) {
    // Browser deltaY sign: positive wheel-down scrolls the pane down.
    input.scroll_accum += delta;
    step := cast(s32) input.scroll_accum;
    if step == 0 return;
    input.scroll_accum -= cast(float) step;

    prior := stencil_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    Mu.input_scroll(0, step);
}
