// Ordered native input routed between the GUI pane and the orbit camera.
//
// A gesture is owned at press time: presses starting in the pane (or its
// open popup) go to MicroUI until release or capture loss, everything else
// drives the shared Orbit mapping (primary drag orbits, Shift + primary or
// middle drag pans, wheel dollies). Wheel over the pane scrolls it instead.
// Keyboard and text events feed the pane's focused controls; text is
// chunked to whole code points fitting MicroUI's 32-byte input buffer.

#import "Basic";
#import "Unicode";
native_input :: #import "Input";

Msdf_Input_Owner :: enum {
    NONE;
    CAMERA;
    GUI
}

Msdf_Input :: struct {
    native_drag: pointer_support.Pointer_Drag = .{ allowed_buttons = 5 };
    drag: pointer_support.Pointer_Drag;
    button: u32;
    events: [..] pointer_support.Pointer_Event;
    owner: Msdf_Input_Owner;
    scroll_accum: float;
    text_chunk: [32] u8;
    text_count: s32;
}

msdf_input_pointer_event :: (demo: *Msdf_Demo, input: *Msdf_Input,
                             event: pointer_support.Pointer_Event, height: float,
                             valid_extent: bool) {
    if event.kind == .WHEEL {
        x := cast(s32) event.x;
        y := cast(s32) event.y;
        if msdf_input_over_gui(demo, x, y) {
            msdf_input_feed_scroll(demo, input, x, y, event.wheel_delta);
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
        if msdf_input_over_gui(demo, x, y) {
            if !primary return;
            input.owner = .GUI;
            input.button = pointer_support.POINTER_LEFT;
            pointer_support.pointer_event_delta(*input.drag, event);
            msdf_gui_feed_down(demo, x, y);
            return;
        }
        if primary && (demo.gui.text_focused || demo.gui.popup) {
            prior := msdf_gui_activate(demo);
            Mu.set_focus(0);
            if demo.gui.popup demo.gui.popup.open = 0;
            msdf_gui_evaluate_scratch(demo);
            context.mu_ctx = prior;
        }

        input.owner = .CAMERA;
        input.button = ifx primary then pointer_support.POINTER_LEFT else pointer_support.POINTER_MIDDLE;
        pointer_support.pointer_event_delta(*input.drag, event);
        return;
    }

    if input.owner == .NONE {
        if event.kind == .MOVE && event.source == .MOUSE
            msdf_gui_feed_move(demo, cast(s32) event.x, cast(s32) event.y);
        return;
    }
    if input.drag.source != event.source || input.drag.pointer_id != event.pointer_id return;

    if event.kind == .MOVE {
        dx, dy, moved := pointer_support.pointer_event_delta(*input.drag, event);
        if input.owner == .GUI {
            msdf_gui_feed_move(demo, cast(s32) event.x, cast(s32) event.y);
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
        if event.source == .MOUSE && event.button != msdf_button_index(input.button) return;
        if input.owner == .GUI {
            msdf_gui_feed_up(demo, cast(s32) event.x, cast(s32) event.y);
            input.owner = .NONE;
        }
    }

    msdf_input_clear_gesture(demo, input);
}

msdf_input_clear_gesture :: (demo: *Msdf_Demo, input: *Msdf_Input) {
    if input.owner == .GUI {
        prior := msdf_gui_activate(demo);
        defer context.mu_ctx = prior;
        pos := demo.gui.ctx.mouse_pos;
        Mu.input_mouseup(cast(s32) pos.x, cast(s32) pos.y, .LEFT);
        msdf_gui_evaluate_scratch(demo);
    }
    pointer_support.pointer_drag_clear(*input.drag);
    input.button = 0;
    input.owner = .NONE;
}

// Feeds one native keyboard/text event to the pane. Text code points are
// encoded and chunked whole; call msdf_input_flush_text after the batch.
msdf_input_keyboard_event :: (demo: *Msdf_Demo, input: *Msdf_Input, event: native_input.Event) {
    if event.type == .TEXT_INPUT {
        msdf_input_text_codepoint(demo, input, event.utf32);
        return;
    }
    if event.type != .KEYBOARD return;

    key: Mu.Key;
    mapped := true;
    if event.key_code == .BACKSPACE key = .BACKSPACE;
    else if event.key_code == .ARROW_LEFT key = .LEFT;
    else if event.key_code == .ARROW_RIGHT key = .RIGHT;
    else if event.key_code == .ENTER key = .RETURN;
    else if event.key_code == .SHIFT key = .SHIFT;
    else if event.key_code == .CTRL key = .CTRL;
    else if event.key_code == .ALT key = .ALT;
    else mapped = false;
    if !mapped return;

    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;
    if event.key_pressed != 0 Mu.input_keydown(key);
    else Mu.input_keyup(key);
}

msdf_input_flush_text :: (demo: *Msdf_Demo, input: *Msdf_Input) {
    if input.text_count <= 0 return;
    msdf_input_flush_chunk(demo, input);
}

// Pointer feeds into MicroUI, mirroring the ui-example adapter: establish
// hover/focus with a scratch evaluation before and after the press, and
// deliver release coordinates while a dragged slider still has focus.
msdf_gui_feed_down :: (demo: *Msdf_Demo, x, y: s32) {
    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    msdf_gui_evaluate_scratch(demo);
    // A popup can overlap another control. Resolve the new hover root before pressing.
    if demo.gui.ctx.next_hover_root != demo.gui.ctx.hover_root msdf_gui_evaluate_scratch(demo);
    Mu.input_mousedown(x, y, .LEFT);
    msdf_gui_evaluate_scratch(demo);
}

msdf_gui_feed_move :: (demo: *Msdf_Demo, x, y: s32) {
    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
}

msdf_gui_feed_up :: (demo: *Msdf_Demo, x, y: s32) {
    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    msdf_gui_evaluate_scratch(demo);
    Mu.input_mouseup(x, y, .LEFT);
    msdf_gui_evaluate_scratch(demo);
}

// Encodes one text code point into the pending input chunk (flushing whole
// code points when the 32-byte MicroUI buffer would overflow).
msdf_input_text_codepoint :: (demo: *Msdf_Demo, input: *Msdf_Input, codepoint: u32) {
    encoded_buf: [4] u8;
    encoded := string.{ data = encoded_buf.data, count = 4 };
    Unicode.character_utf32_to_utf8(codepoint, *encoded);

    if input.text_count + cast(s32) encoded.count > 32 msdf_input_flush_chunk(demo, input);
    for byte, index: encoded input.text_chunk[input.text_count + cast(s32) index] = byte;
    input.text_count += cast(s32) encoded.count;
}

#scope_file

pointer_support :: #import "Example_Support";

msdf_button_index :: (button: u32) -> u32 {
    if button == pointer_support.POINTER_MIDDLE return 1;
    return 0;
}

msdf_input_over_gui :: (demo: *Msdf_Demo, x, y: s32) -> bool {
    if msdf_point_in_rect(demo.gui.pane_rect, x, y) return true;
    if demo.gui.popup && msdf_point_in_rect(demo.gui.popup_rect, x, y) return true;
    return false;
}

msdf_point_in_rect :: (rect: Mu.Rect, x, y: s32) -> bool {
    return x >= rect.x && x < rect.x + rect.w && y >= rect.y && y < rect.y + rect.h;
}

msdf_input_feed_scroll :: (demo: *Msdf_Demo, input: *Msdf_Input, x, y: s32, delta: float) {
    // Browser deltaY sign: positive wheel-down scrolls the pane down.
    input.scroll_accum += delta;
    step := cast(s32) input.scroll_accum;
    if step == 0 return;
    input.scroll_accum -= cast(float) step;

    prior := msdf_gui_activate(demo);
    defer context.mu_ctx = prior;
    Mu.input_mousemove(x, y);
    Mu.input_scroll(0, step);
}

msdf_input_flush_chunk :: (demo: *Msdf_Demo, input: *Msdf_Input) {
    if input.text_count <= 0 return;

    prior := msdf_gui_activate(demo);
    chunk := string.{ data = input.text_chunk.data, count = cast(int) input.text_count };
    Mu.input_text(chunk);
    context.mu_ctx = prior;

    input.text_count = 0;
    msdf_gui_evaluate_scratch(demo);
}
