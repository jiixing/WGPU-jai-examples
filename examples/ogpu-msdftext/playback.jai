// Reveal playback for the MSDF text: preset application onto the material
// uniforms (the upstream MSDFText.animate mapping), timeline span, and
// play/reverse/seek state. The WGSL evaluates the stagger and easing per
// glyph from uTimeline; this side only advances time.

#import "Basic";

// Selector ids, matching the upstream SPLIT/MASK/ORDER/EASE/WIPE tables.
TEXT_SPLIT_CHARS :: cast(u32) 0;
TEXT_SPLIT_WORDS :: cast(u32) 1;
TEXT_SPLIT_LINES :: cast(u32) 2;

TEXT_MASK_NONE :: cast(u32) 0;
TEXT_MASK_CHARS :: cast(u32) 1;
TEXT_MASK_WORDS :: cast(u32) 2;
TEXT_MASK_LINES :: cast(u32) 3;

TEXT_ORDER_START :: cast(u32) 0;
TEXT_ORDER_END :: cast(u32) 1;
TEXT_ORDER_CENTER :: cast(u32) 2;
TEXT_ORDER_EDGES :: cast(u32) 3;
TEXT_ORDER_RANDOM :: cast(u32) 4;

Text_Playhead :: struct {
    time: float;
    direction: s32;
    just_started: bool;
}

text_apply_preset :: (text: *Msdf_Text, preset: *Text_Preset,
                      split: u32, mask: u32, order: u32, ease: u32,
                      duration: float, stagger: float) {
    deg := cast(float) (3.14159265 / 180.0);
    scale := preset.from_scale;

    text.values.uStaggerBy = split;
    text.values.uMaskBy = mask;
    text.values.uOrder = order;
    text.values.uEase = ease;
    text.values.uSeed = 1;
    text.values.uDuration = duration;
    text.values.uStagger = stagger;
    text.values.uOrigin = preset.origin;
    text.values.uOffset = .[preset.from_offset[0] * TEXT_SIZE,
                            preset.from_offset[1] * TEXT_SIZE,
                            preset.from_offset[2] * TEXT_SIZE];
    text.values.uOffsetPercent = .[preset.from_offset_percent[0] / 100.0,
                                  preset.from_offset_percent[1] / 100.0];
    text.values.uRotation = .[preset.from_rotation[0] * deg,
                              preset.from_rotation[1] * deg,
                              preset.from_rotation[2] * deg];
    text.values.uScale = scale;
    text.values.uOpacity = preset.from_opacity;
    text.values.uBlur = preset.from_blur;
    text.values.uWipe = preset.wipe;
    text.values.uWipeSoftness = preset.wipe_softness;

    text.reveal_split = split;
    text.reveal_order = order;
    text.reveal_duration = duration;
    text.reveal_stagger = stagger;
    text.total_duration = text_span(text);
    text_stop(text);
    text.time = 0;
    text.values.uTimeline = 0;
}

// Timeline length: duration plus the stagger span of the split unit count
// (center/edges orders span only half). Mirrors the shader's unitOrder.
text_span :: (text: *Msdf_Text) -> float {
    count := cast(float) text.counts[text.reveal_split];
    max_order := max(count - 1.0, 0.0);
    if text.reveal_order == TEXT_ORDER_CENTER || text.reveal_order == TEXT_ORDER_EDGES {
        max_order *= 0.5;
    }
    return text.reveal_duration + text.reveal_stagger * max_order;
}

text_play :: (text: *Msdf_Text) {
    if text.time >= text.total_duration text_seek(text, 0);
    text.direction = 1;
    text.just_started = true;
}

text_reverse :: (text: *Msdf_Text) {
    text.direction = -1;
    text.just_started = true;
}

text_stop :: (text: *Msdf_Text) {
    text.direction = 0;
    text.just_started = false;
}

text_seek :: (text: *Msdf_Text, time: float) {
    text.time = clamp(time, 0.0, text.total_duration);
    text.values.uTimeline = text.time;
}

text_progress :: (text: *Msdf_Text) -> float {
    if text.total_duration <= 0 return 1;
    return clamp(text.time, 0.0, text.total_duration) / text.total_duration;
}

// Advances playback by one frame delta; stops at either endpoint.
text_advance :: (text: *Msdf_Text, delta: float) {
    if text.direction == 0 return;
    next := text.time + delta * cast(float) text.direction;
    text_seek(text, next);
    if text.direction > 0 && text.time >= text.total_duration text_stop(text);
    if text.direction < 0 && text.time <= 0 text_stop(text);
}
