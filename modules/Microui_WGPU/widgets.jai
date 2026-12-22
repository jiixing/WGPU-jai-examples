// Widget helpers built on Microui-Jai for apps rendering through this
// module's commands pass. Module imports (Basic, Mu) are declared in
// font.jai; all files of this module share one scope.

// Mu.slider uses the float address in its ID, so keep it stable across UI evaluations.
#add_context microui_wgpu_slider_value: float64;

// A 0..255 slider bound to one byte channel. The channel pointer keeps each control distinct.
u8_slider :: (value: *u8) -> Mu.Res {
    if !value {
        log_error("Microui_WGPU: u8_slider on a null channel");
        return cast(Mu.Res) 0;
    }

    Mu.push_id(value);
    defer Mu.pop_id();

    context.microui_wgpu_slider_value = cast(float64) value.*;
    res := Mu.slider(*context.microui_wgpu_slider_value, 0.0, 255.0, 1.0, .{ trailing_width = 0 }, .ALIGNCENTER);
    value.* = cast(u8) context.microui_wgpu_slider_value;
    return res;
}

// Result of one rgba_sliders row: whether any channel changed this
// evaluation, plus the laid-out rects for the label, visible sliders and
// swatch. An omitted alpha slider has an empty rect.
Rgba_Slider_Row :: struct {
    changed: bool;
    label_rect: Mu.Rect;
    channel_rects: [4] Mu.Rect;
    swatch_rect: Mu.Rect;
}

// One color row with 0..255 sliders and a swatch. `edit_alpha = false`
// draws three sliders and an opaque swatch. An empty label selects "RGBA:"
// or "RGB:". Call between Mu.begin and Mu.end on the active context.
rgba_sliders :: (color: *Mu.Color, height: s32 = 0, edit_alpha: bool = true,
                label: string = "") -> row: Rgba_Slider_Row {
    if !color {
        log_error("Microui_WGPU: rgba_sliders on a null color");
        return row;
    }

    // Column widths are shares of the layout body, which the container
    // insets by the style padding on both sides; sizing from the full rect
    // would overflow it and toggle the container's scrollbars every frame.
    style := context.mu_ctx.style;
    body_w := Mu.get_current_container().body.w - style.padding * 2;
    slider_count := cast(s32) (ifx edit_alpha then 4 else 3);
    available := body_w - style.spacing * (slider_count + 1);
    if available < slider_count + 2 return row;

    label := ifx label.count > 0 then label else ifx edit_alpha then "RGBA:" else "RGB:";
    label_text_w := cast(s32) context.mu_ctx.text_width(style.font, label) + 8;
    label_w := min(max((body_w * 16) / 100, label_text_w), available - slider_count - 1);
    slider_share := cast(s32) (ifx edit_alpha then 17 else 22);
    slider_w := min(max((body_w * slider_share) / 100, 16), (available - label_w - 1) / slider_count);
    widths: [6] s32;
    widths[0] = label_w;
    for index: 1..slider_count widths[index] = slider_w;
    widths[slider_count + 1] = -1;
    Mu.layout_row(array_view(widths, 0, slider_count + 2), height);
    Mu.label(label);
    row.label_rect = context.mu_ctx.last_rect;

    channels: [4] *u8 = .[*color.r, *color.g, *color.b, *color.a];
    for channel, index: array_view(channels, 0, slider_count) {
        res := u8_slider(channel);
        if cast(bool) (res & Mu.Res.CHANGE) row.changed = true;
        row.channel_rects[index] = context.mu_ctx.last_rect;
    }

    row.swatch_rect = Mu.layout_next();
    swatch := color.*;
    if !edit_alpha swatch.a = 255;
    Mu.draw_rect(row.swatch_rect, swatch);
    return row;
}
