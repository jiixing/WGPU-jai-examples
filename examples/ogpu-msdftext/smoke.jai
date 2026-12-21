// Offscreen ogpu-msdftext checks: atlas validation and decode, layout
// oracle against the baked font, the 25-field uniform record, pixel gates
// for fill/outline/wireframe/blur, playback spans, GUI ownership (slider
// drag, camera press, wheel routing, text edit), callback failure, and
// partial-init cleanup. Build with:
//   jaic -import_dir modules examples/ogpu-msdftext/smoke.jai -exe .build/ogpu_msdftext_smoke.exe

#import "Basic"()(MEMORY_DEBUGGER = true, VISUALIZE_MEMORY_DEBUGGER = false);
#import "Math";
#import "File";
#import "System";
#import "String";
#import "Extensions/WebGPU";
#import "Extensions/Image";
#load "font-atlas.jai";
#load "text-layout.jai";
#load "playback.jai";
#load "text-scene.jai";
#load "gui.jai";
#load "input.jai";

checks, failures: s64;

main :: () {
    ok := run_smoke();
    report := make_leak_report();
    count, bytes: s64;
    for summary: report.sorted_summaries {
        count += summary.count;
        bytes += summary.bytes;
    }
    if count != 0 log_leak_report(report);
    print("ogpu msdftext smoke memory: % allocations, % bytes leaked\n", count, bytes);
    deinit(*report);
    if !ok || count != 0 exit(1);
}

run_smoke :: () -> bool {
    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("ogpu msdftext smoke: could not create an instance");
        return false;
    }
    defer wgpuInstanceRelease(instance);

    adapter := webgpu_request_adapter(instance);
    if !adapter {
        log_error("ogpu msdftext smoke: no GPU adapter");
        return false;
    }
    defer wgpuAdapterRelease(adapter);

    device := support.request_device(instance, adapter);
    if !device {
        log_error("ogpu msdftext smoke: could not create a device");
        return false;
    }
    defer wgpuDeviceRelease(device);

    queue := wgpuDeviceGetQueue(device);
    defer wgpuQueueRelease(queue);

    smoke_check_atlas_validation();

    demo: Msdf_Demo;
    defer msdf_demo_deinit(*demo);

    wgpuDevicePushErrorScope(device, .Validation);
    created := msdf_demo_init(*demo, .{ device = device, queue = queue, format = .RGBA8Unorm }, 640, 480);
    error_type, message := webgpu_pop_error_scope(instance, device);
    msdfcheck(error_type == .NoError, "demo creation validation: %: %", error_type, message);
    if !msdfcheck(created, "demo init failed") return false;

    target, target_ok := ogpu.create_offscreen_target(*demo.renderer.gpu, .{ width = 640, height = 480 });
    if !msdfcheck(target_ok, "offscreen target failed") return false;
    defer ogpu.destroy_offscreen_target(*target);

    smoke_check_reflection(*demo);
    smoke_check_png_decode(*demo);
    smoke_check_layout(*demo);
    smoke_check_playback(*demo);
    smoke_check_render_gates(*demo, *target, instance, device, queue);
    smoke_check_gui(*demo, *target, instance, device, queue);
    smoke_check_callback_failure(*demo, *target);
    smoke_check_partial_inits(device, queue);

    print("ogpu msdftext smoke: % checks, % failed\n", checks, failures);
    return failures == 0;
}

msdfcheck :: (ok: bool, message: string, args: ..Any) -> bool {
    checks += 1;
    if ok return true;
    failures += 1;
    print("FAIL: %\n", tprint(message, ..args));
    return false;
}

// --- atlas validation units (no GPU) ---

smoke_atlas_file :: (kind: s32) -> Msdf_Atlas_File {
    file := Msdf_Atlas_File.{
        atlas = .{ type = "mtsdf", distanceRange = 16, distanceRangeEm = 1.0 / 3.0,
                   size = 48, width = 64, height = 64, yOrigin = "bottom" },
        metrics = .{ emSize = 1000, lineHeight = 1.362, ascender = 1.069,
                     descender = -0.293, underlineY = -0.1, underlineThickness = 0.05 },
    };
    glyph := Msdf_Glyph_File.{
        unicode = 0x3f, advance = 0.5,
        planeBounds = .{ left = -0.1, bottom = -0.1, right = 0.6, top = 0.8 },
        atlasBounds = .{ left = 2, bottom = 2, right = 20, top = 30 },
    };
    array_add(*file.glyphs, glyph);
    if kind == 1 file.atlas.type = "sdf";
    if kind == 2 array_add(*file.glyphs, glyph);
    if kind == 3 file.glyphs[0].atlasBounds = .{};
    if kind == 4 file.glyphs[0].atlasBounds.right = 65;
    return file;
}

smoke_check_atlas_validation :: () {
    valid := smoke_atlas_file(0);
    msdfcheck(msdf_font_validate(*valid), "valid synthetic atlas was rejected");
    array_add(*valid.glyphs, .{ unicode = 0xfffd, advance = 0.5 });
    bottom: Msdf_Font;
    defer msdf_font_free(*bottom);
    msdfcheck(msdf_font_fill(*bottom, *valid), "bottom-origin font could not be filled");

    valid.atlas.yOrigin = "top";
    valid.metrics.ascender = -valid.metrics.ascender;
    valid.metrics.descender = -valid.metrics.descender;
    g := *valid.glyphs[0];
    g.planeBounds.bottom = -g.planeBounds.bottom;
    g.planeBounds.top = -g.planeBounds.top;
    g.atlasBounds.bottom = 64 - g.atlasBounds.bottom;
    g.atlasBounds.top = 64 - g.atlasBounds.top;
    top: Msdf_Font;
    defer msdf_font_free(*top);
    msdfcheck(msdf_font_validate(*valid) && msdf_font_fill(*top, *valid),
              "top-origin font could not be filled");
    if top.glyphs.count == 2 && bottom.glyphs.count == 2 {
        msdfcheck(top.glyphs[0].has_plane && !top.glyphs[1].has_plane,
                  "top-origin visible and advance-only glyphs were confused");
        for index: 0..3 {
            msdfcheck(top.glyphs[0].plane[index] == bottom.glyphs[0].plane[index] &&
                      top.glyphs[0].uv[index] == bottom.glyphs[0].uv[index],
                      "top and bottom atlas differ at component %", index);
        }
    }
    array_free(valid.glyphs);
    array_free(valid.kerning);

    for kind: 1..4 {
        bad := smoke_atlas_file(cast(s32) kind);
        msdfcheck(!msdf_font_validate(*bad), "invalid atlas kind % was accepted", kind);
        array_free(bad.glyphs);
        array_free(bad.kerning);
    }

    missing, missing_ok := msdf_load_atlas_file("assets/ogpu/msdftext/does-not-exist.json");
    msdfcheck(!missing_ok, "missing atlas JSON unexpectedly loaded");
    _ = missing;
}

// --- reflection record ---

smoke_check_reflection :: (demo: *Msdf_Demo) {
    record: ogpu.tgpu.Uniform_Record;
    found := false;
    for binding: demo.shader.reflection.bindings {
        if binding.group == 0 && binding.binding == 0 && binding.name == "uniforms" {
            record = binding.record;
            found = true;
        }
    }
    msdfcheck(found, "shader has no group(0) uniforms binding");
    if !found return;
    msdfcheck(record.field_count == 25 && record.stride == 176 && record.align == 16,
              "uniform record is % fields / % stride / % align, expected 25 / 176 / 16",
              record.field_count, record.stride, record.align);
    msdfcheck(record.fields[2].name == "uOffset" && record.fields[2].kind == .VEC3F && record.fields[2].offset == 32,
              "uOffset field is % % %", record.fields[2].name, record.fields[2].kind, record.fields[2].offset);
    msdfcheck(record.fields[17].name == "uEmPx" && record.fields[17].kind == .F32 && record.fields[17].offset == 136,
              "uEmPx field is % % %", record.fields[17].name, record.fields[17].kind, record.fields[17].offset);
    msdfcheck(record.fields[18].name == "uStaggerBy" && record.fields[18].kind == .U32 && record.fields[18].offset == 140,
              "uStaggerBy field is % % %", record.fields[18].name, record.fields[18].kind, record.fields[18].offset);
    msdfcheck(record.fields[24].name == "uWireframe" && record.fields[24].kind == .F32 && record.fields[24].offset == 164,
              "uWireframe field is % % %", record.fields[24].name, record.fields[24].kind, record.fields[24].offset);

    msdfcheck(text_uniform_layout_ok(), "host Text_Uniforms layout disagrees with WGSL offsets");
    msdfcheck(demo.text.values.uPxRange == demo.font.px_range && demo.font.px_range == 16 &&
              demo.font.em_px == 48 && demo.font.pad_em > 0.16 && demo.font.pad_em < 0.17,
              "font px range/em/pad are % % %", demo.font.px_range, demo.font.em_px, demo.font.pad_em);

    over, parsed := tgpu.reflectWGSL(#string WGSL
        struct Over {
            a: f32, b: f32, c: f32, d: f32, e: f32, f: f32, g: f32, h: f32, i: f32,
            j: f32, k: f32, l: f32, m: f32, n: f32, o: f32, p: f32, q: f32, r: f32,
            s: f32, t: f32, u: f32, v: f32, w: f32, x: f32, y: f32, z: f32,
        }
        @group(0) @binding(0) var<uniform> over: Over;
        @vertex fn vs() -> @builtin(position) vec4f { return vec4f(over.z); }
        @fragment fn fs() -> @location(0) vec4f { return vec4f(1.0); }
        WGSL
    );
    defer tgpu.release(*over);
    msdfcheck(parsed && !tgpu.selectWGSLInterfaces(*over, "vs", "fs"),
              "26-field reflected uniform did not reach the size limit");
}

// --- PNG decode independence ---

smoke_check_png_decode :: (demo: *Msdf_Demo) {
    image, ok := support.load_rgba8(MSDF_ATLAS_PNG);
    msdfcheck(ok, "atlas PNG did not decode");
    if !ok return;
    defer support.free_rgba8(*image);

    msdfcheck(image.width == 1024 && image.height == 512,
              "decoded atlas is %x%, expected 1024x512", image.width, image.height);

    // The 'A' plane must contain texels whose RGB distance exceeds the true
    // sdf alpha — a premultiplying decode would destroy that relationship.
    a_glyph := msdf_font_glyph(*demo.font, 0x41);
    msdfcheck(a_glyph != null && a_glyph.has_plane, "font lacks a usable 'A' glyph");
    if !a_glyph return;

    u0 := cast(s32) (a_glyph.uv[0] * cast(float) image.width);
    u1 := cast(s32) (a_glyph.uv[2] * cast(float) image.width);
    v0 := cast(s32) (a_glyph.uv[3] * cast(float) image.height);
    v1 := cast(s32) (a_glyph.uv[1] * cast(float) image.height);
    straight := false;
    for y: v0..v1 {
        for x: u0..u1 {
            base := (y * image.width + x) * 4;
            r := cast(s32) image.pixels[base];
            a := cast(s32) image.pixels[base + 3];
            if r > 0 && r > a + 10 straight = true;
        }
    }
    msdfcheck(straight, "atlas decode looks premultiplied (no texel with rgb > alpha in 'A')");
}

// --- layout oracle ---

smoke_layout :: (demo: *Msdf_Demo, text: string) -> Text_Layout {
    return layout_text(*demo.font, text, TEXT_SIZE, TEXT_WRAP, TEXT_LINE_HEIGHT, TEXT_LETTER_SPACING);
}

// Independent pen oracle for one word: advances + kerning + letter spacing
// over its characters, minus the trailing spacing.
smoke_word_pen :: (font: *Msdf_Font, word: string) -> float {
    width: float;
    prev_cp: u32;
    for byte: word {
        cp := cast(u32) byte;
        g := msdf_font_glyph(font, cp);
        if g width += msdf_font_kerning(font, prev_cp, cp) + g.advance + TEXT_LETTER_SPACING;
        prev_cp = cp;
    }
    return width - TEXT_LETTER_SPACING;
}

smoke_check_layout :: (demo: *Msdf_Demo) {
    font := *demo.font;

    panic := smoke_layout(demo, "don't panic");
    msdfcheck(panic.glyphs.count == 10 && panic.counts[1] == 2 && panic.counts[2] == 2,
              "don't panic layout counts are glyphs % words % lines %, expected 10/2/2 (wrap 4)",
              panic.glyphs.count, panic.counts[1], panic.counts[2]);
    msdfcheck(panic.bounds[2] > panic.bounds[0] && panic.bounds[3] > panic.bounds[1],
              "don't panic bounds are degenerate: %", panic.bounds);

    // Wrapped at width 4, so block width is the longer of the two lines.
    expected_block := max(smoke_word_pen(font, "don't"), smoke_word_pen(font, "panic"));
    msdfcheck(abs(panic.width - expected_block) < 0.001,
              "wrapped block width % != pen oracle %", panic.width, expected_block);
    text_layout_free(*panic);

    empty := smoke_layout(demo, "");
    msdfcheck(empty.glyphs.count == 0 && empty.counts[2] == 1 &&
              empty.bounds[0] == 0 && empty.bounds[2] == 0,
              "empty layout is glyphs % lines % bounds %", empty.glyphs.count, empty.counts[2], empty.bounds);
    text_layout_free(*empty);

    pair := smoke_layout(demo, "a b");
    msdfcheck(pair.glyphs.count == 2 && pair.counts[1] == 2,
              "'a b' layout is glyphs % words %, expected 2/2 (space advance-only)",
              pair.glyphs.count, pair.counts[1]);
    text_layout_free(*pair);

    broken := smoke_layout(demo, "a\nb");
    msdfcheck(broken.counts[2] == 2 && broken.glyphs.count == 2 && broken.glyphs[1].line_id == 1,
              "line-break layout is lines % glyphs % second line %",
              broken.counts[2], broken.glyphs.count, ifx broken.glyphs.count > 1 then broken.glyphs[1].line_id else -1);
    text_layout_free(*broken);

    long_word := smoke_layout(demo, "aaaaaaaaaa");
    msdfcheck(long_word.counts[2] == 1 && long_word.glyphs.count == 10,
              "long word layout is lines % glyphs %, expected one overflowing line",
              long_word.counts[2], long_word.glyphs.count);
    text_layout_free(*long_word);

    wrapped := layout_text(*demo.font, "aaaa bbbb", TEXT_SIZE, 2.0, TEXT_LINE_HEIGHT, TEXT_LETTER_SPACING);
    msdfcheck(wrapped.counts[2] == 2 && wrapped.glyphs.count == 8 && wrapped.glyphs[4].line_id == 1,
              "wrapped layout is lines % glyphs % fifth line %",
              wrapped.counts[2], wrapped.glyphs.count, ifx wrapped.glyphs.count > 4 then wrapped.glyphs[4].line_id else -1);
    text_layout_free(*wrapped);

    fallback := smoke_layout(demo, "a?b");
    question := msdf_font_glyph(font, 0x3f);
    msdfcheck(fallback.glyphs.count == 3, "fallback layout glyphs % != 3", fallback.glyphs.count);
    text_layout_free(*fallback);

    cjk_text := "a中b";
    cjk := smoke_layout(demo, cjk_text);
    msdfcheck(cjk.glyphs.count == 3 && question != null,
              "CJK fallback layout glyphs % != 3", cjk.glyphs.count);
    if cjk.glyphs.count == 3 && question != null {
        middle := cjk.glyphs[1];
        msdfcheck(middle.uv[0] == question.uv[0] && middle.uv[2] == question.uv[2],
                  "CJK glyph did not fall back to '?' (uv % vs %)", middle.uv, question.uv);
    }
    text_layout_free(*cjk);

    descender := smoke_layout(demo, "g");
    msdfcheck(descender.bounds[1] < 0, "'g' layout bottom % is not below the baseline", descender.bounds[1]);
    text_layout_free(*descender);

    kern := msdf_font_kerning(font, 0x41, 0x56);
    msdfcheck(abs(kern + 0.04) < 0.000_001, "Noto Sans AV GPOS pair is % em", kern);
    av := smoke_layout(demo, "AV");
    if av.glyphs.count == 2 {
        a := msdf_font_glyph(font, 0x41);
        v := msdf_font_glyph(font, 0x56);
        expected := a.advance + TEXT_LETTER_SPACING - 0.04 + v.plane[0] - a.plane[0];
        actual := av.glyphs[1].rect[0] - av.glyphs[0].rect[0];
        msdfcheck(abs(actual - expected) < 0.000_1, "AV pen separation % expected %", actual, expected);
    } else {
        msdfcheck(false, "AV did not yield two glyphs");
    }
    text_layout_free(*av);
}

// --- playback ---

smoke_check_playback :: (demo: *Msdf_Demo) {
    text := *demo.text;

    reference_splits := u32.[2, 0, 1, 2, 0, 0, 0, 1, 0];
    reference_masks := u32.[3, 3, 2, 0, 0, 0, 0, 0, 0];
    reference_orders := u32.[0, 0, 0, 0, 0, 0, 4, 0, 2];
    reference_eases := u32.[5, 4, 3, 9, 2, 3, 2, 6, 6];
    reference_durations := float.[1.1, 0.9, 1.0, 1.2, 0.6, 0.8, 1.0, 1.1, 0.7];
    reference_staggers := float.[0.12, 0.02, 0.06, 0.1, 0.025, 0.025, 0.03, 0.08, 0.03];
    for preset, index: TEXT_PRESETS {
        msdfcheck(preset.split == reference_splits[index] && preset.mask == reference_masks[index] &&
                  preset.order == reference_orders[index] && preset.ease == reference_eases[index] &&
                  preset.duration == reference_durations[index] && preset.stagger == reference_staggers[index] &&
                  demo.gui.preset_names[index] == preset.name,
                  "preset % disagrees with the reference defaults", preset.name);
    }

    // lines-slide defaults from demo init on the two-line wrapped text.
    msdfcheck(abs(text.total_duration - 1.22) < 0.001,
              "lines-slide span % != 1.22 on two lines", text.total_duration);
    msdfcheck(text.values.uStaggerBy == TEXT_SPLIT_LINES && text.values.uMaskBy == TEXT_MASK_LINES &&
              text.values.uEase == 5 && text.direction == 1,
              "initial preset fields are stagger % mask % ease % direction %",
              text.values.uStaggerBy, text.values.uMaskBy, text.values.uEase, text.direction);

    text_seek(text, 99);
    msdfcheck(text.time == text.total_duration && text_progress(text) == 1,
              "seek past end gave time % progress %", text.time, text_progress(text));
    text_play(text);
    msdfcheck(text.time == 0 && text.direction == 1,
              "play at end restarted to time % direction %", text.time, text.direction);
    text_advance(text, 99);
    msdfcheck(text.time == text.total_duration && text.direction == 0,
              "play advance ended at time % direction %", text.time, text.direction);
    text_reverse(text);
    text_advance(text, 99);
    msdfcheck(text.time == 0 && text.direction == 0,
              "reverse advance ended at time % direction %", text.time, text.direction);
    text_seek(text, text.total_duration * 0.5);
    msdfcheck(abs(text_progress(text) - 0.5) < 0.001, "midpoint progress % != 0.5", text_progress(text));

    // Two-line span and a center-ordered preset with mapped fields.
    saved := text_set_text(demo, "a\nb");
    msdfcheck(saved, "two-line set_text failed");
    demo_replay(demo);
    msdfcheck(abs(text.total_duration - 1.22) < 0.001,
              "two-line lines-slide span % != 1.22", text.total_duration);

    pop := *TEXT_PRESETS[8];
    text_apply_preset(text, pop, pop.split, pop.mask, pop.order, pop.ease, pop.duration, pop.stagger);
    msdfcheck(text.values.uOrder == TEXT_ORDER_CENTER && text.values.uScale[0] == 0 &&
              text.values.uRotation[2] < -0.4,
              "chars-pop fields are order % scale % rotation-z %",
              text.values.uOrder, text.values.uScale[0], text.values.uRotation[2]);

    blur := *TEXT_PRESETS[6];
    text_apply_preset(text, blur, blur.split, blur.mask, blur.order, blur.ease, blur.duration, blur.stagger);
    msdfcheck(text.values.uBlur == 0.12 && text.values.uOrder == TEXT_ORDER_RANDOM,
              "chars-blur fields are blur % order %", text.values.uBlur, text.values.uOrder);

    text_set_text(demo, "don't panic");
    demo_replay(demo);
}

// --- pixel helpers ---

smoke_pixel :: (pixels: [] u8, width, x, y: s32) -> [4] s32 {
    base := (cast(s64) y * cast(s64) width + cast(s64) x) * 4;
    return .[cast(s32) pixels[base], cast(s32) pixels[base + 1],
              cast(s32) pixels[base + 2], cast(s32) pixels[base + 3]];
}

smoke_dark_left :: (pixels: [] u8, width, height, x_max: s32) -> s64 {
    dark: s64;
    for y: 0..height - 1 {
        for x: 0..x_max - 1 {
            p := smoke_pixel(pixels, width, x, y);
            if p[0] < 60 && p[1] < 60 && p[2] < 60 dark += 1;
        }
    }
    return dark;
}

smoke_orange :: (pixels: [] u8, width, height, x_max: s32) -> s64 {
    orange: s64;
    for y: 0..height - 1 {
        for x: 0..x_max - 1 {
            p := smoke_pixel(pixels, width, x, y);
            if p[0] > 180 && p[1] > 60 && p[1] < 170 && p[2] < 120 && p[0] > p[1] + 60 orange += 1;
        }
    }
    return orange;
}

smoke_midgrey_left :: (pixels: [] u8, width, height, x_max: s32) -> s64 {
    grey: s64;
    for y: 0..height - 1 {
        for x: 0..x_max - 1 {
            p := smoke_pixel(pixels, width, x, y);
            spread := max(max(p[0], p[1]), p[2]) - min(min(p[0], p[1]), p[2]);
            avg := (p[0] + p[1] + p[2]) / 3;
            if avg > 70 && avg < 200 && spread < 25 grey += 1;
        }
    }
    return grey;
}

smoke_render :: (demo: *Msdf_Demo, target: *ogpu.Offscreen_Target, instance: WGPUInstance,
                device: WGPUDevice, queue: WGPUQueue, delta: float) -> [] u8 {
    status := msdf_demo_update(demo, delta, target);
    msdfcheck(status == .DRAWN, "demo update status % != DRAWN", cast(s32) status);
    return webgpu_read_texture(instance, device, queue, target.texture, target.width, target.height);
}

smoke_write_preview :: (pixels: [] u8, width, height: s32, name: string) {
    image := Image.{ width = width, height = height, format = .RGBA8, pixels = pixels };
    png := encode_png(image);
    defer free(png.data);
    path := tprint("%1%2", path_strip_filename(get_path_of_running_executable()), name);
    msdfcheck(write_entire_file(path, png.data, png.count), "could not write preview '%'", path);
}

// --- render gates ---

smoke_check_render_gates :: (demo: *Msdf_Demo, target: ogpu.Offscreen_Target,
                             instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    text := *demo.text;
    pane_left := demo.gui.pane_rect.x;
    if pane_left <= 0 pane_left = target.width - GUI_PANE_WIDTH - 8;
    // The recorded container rect can sit a couple of pixels inside the
    // drawn window edge; keep the text-side counts clear of it.
    pane_left -= 4;

    // Rest state: black fill on white, no outline.
    demo_replay(demo);
    text_seek(text, text.total_duration);
    pixels := smoke_render(demo, *target, instance, device, queue, 0);
    defer array_free(pixels);
    msdfcheck(pixels.count == target.width * target.height * 4, "rest readback has % bytes", pixels.count);
    if pixels.count != target.width * target.height * 4 return;

    rest_dark := smoke_dark_left(pixels, target.width, target.height, pane_left);
    rest_grey := smoke_midgrey_left(pixels, target.width, target.height, pane_left);
    rest_orange := smoke_orange(pixels, target.width, target.height, pane_left);
    msdfcheck(rest_dark > 800, "rest frame has only % dark text pixels left of the pane", rest_dark);
    msdfcheck(rest_orange < 10, "rest frame has % orange pixels without an outline", rest_orange);
    msdfcheck(rest_grey > 0, "rest frame has no antialiased edge pixels");

    corner := smoke_pixel(pixels, target.width, 3, target.height - 4);
    msdfcheck(corner[0] > 240 && corner[1] > 240 && corner[2] > 240,
              "clear corner is (%, %, %), expected white", corner[0], corner[1], corner[2]);

    pane_pixel := smoke_pixel(pixels, target.width, pane_left + 4, 12);
    msdfcheck(pane_pixel[0] < 70 && pane_pixel[1] < 70 && pane_pixel[2] < 70,
              "pane interior at (%..) is (%, %, %), expected the dark pane",
              pane_left + 4, pane_pixel[0], pane_pixel[1], pane_pixel[2]);

    smoke_write_preview(pixels, target.width, target.height, "ogpu_msdftext_smoke.png");

    // Outline ring in the outline colour at the max slider value.
    demo.gui.params.outline = 0.12;
    text.values.uOutline = 0.12;
    outlined := smoke_render(demo, *target, instance, device, queue, 0);
    orange := smoke_orange(outlined, target.width, target.height, pane_left);
    msdfcheck(orange > 100, "outline frame has only % orange pixels", orange);
    array_free(outlined);
    demo.gui.params.outline = 0;
    text.values.uOutline = 0;

    // Wireframe at t=0: the mask hides the fill, quads still draw.
    text_seek(text, 0);
    text.values.uWireframe = 0;
    masked := smoke_render(demo, *target, instance, device, queue, 0);
    masked_dark := smoke_dark_left(masked, target.width, target.height, pane_left);
    msdfcheck(masked_dark < 30, "masked t=0 frame has % dark pixels, expected ~none", masked_dark);
    array_free(masked);

    text.values.uWireframe = 1.0;
    wire := smoke_render(demo, *target, instance, device, queue, 0);
    wire_dark := smoke_dark_left(wire, target.width, target.height, pane_left);
    msdfcheck(wire_dark > masked_dark + 80,
              "wireframe frame has % dark pixels vs % masked", wire_dark, masked_dark);
    array_free(wire);
    text.values.uWireframe = 0;

    // Blur at mid-reveal: fewer core pixels, more grey than rest.
    blur := *TEXT_PRESETS[6];
    text_apply_preset(text, blur, blur.split, blur.mask, blur.order, blur.ease, blur.duration, blur.stagger);
    text_seek(text, text.total_duration * 0.5);
    blurred := smoke_render(demo, *target, instance, device, queue, 0);
    blur_dark := smoke_dark_left(blurred, target.width, target.height, pane_left);
    blur_grey := smoke_midgrey_left(blurred, target.width, target.height, pane_left);
    msdfcheck(blur_grey > rest_grey && blur_dark < rest_dark,
              "blur frame dark % grey % vs rest dark % grey %", blur_dark, blur_grey, rest_dark, rest_grey);
    array_free(blurred);

    for index: s32.[1, 2, 5] {
        preset := *TEXT_PRESETS[index];
        text_apply_preset(text, preset, preset.split, preset.mask, preset.order,
                          preset.ease, preset.duration, preset.stagger);
        text_seek(text, text.total_duration * 0.35);
        middle := smoke_render(demo, *target, instance, device, queue, 0);
        dark := smoke_dark_left(middle, target.width, target.height, pane_left);
        msdfcheck(dark > 30 && dark < rest_dark - 30,
                  "% at progress 0.35 had % dark pixels, rest had %", preset.name, dark, rest_dark);
        array_free(middle);
    }

    // Empty text hides the mesh entirely.
    msdfcheck(text_set_text(demo, ""), "empty set_text failed");
    msdfcheck(demo.text.glyph_count == 0 && demo.text.mesh.manual_render,
              "empty text glyphs % manual_render %", demo.text.glyph_count, demo.text.mesh.manual_render);
    empty := smoke_render(demo, *target, instance, device, queue, 0);
    empty_dark := smoke_dark_left(empty, target.width, target.height, pane_left);
    msdfcheck(empty_dark < 30, "empty-text frame has % dark pixels", empty_dark);
    array_free(empty);

    msdfcheck(text_set_text(demo, "don't panic"), "restore set_text failed");
    demo_replay(demo);
    text_seek(text, text.total_duration);
}

// --- GUI integration ---

smoke_pointer :: (kind: support.Pointer_Kind, x, y: s32,
                  buttons: u32 = 0, button: u32 = 0) -> support.Pointer_Event {
    return .{
        kind = kind,
        source = .MOUSE,
        x = cast(float) x,
        y = cast(float) y,
        buttons = buttons,
        button = button,
    };
}

smoke_key :: (code: native_input.Key_Code, pressed: bool) -> native_input.Event {
    event: native_input.Event;
    event.type = .KEYBOARD;
    event.key_code = code;
    event.key_pressed = ifx pressed then 1 else 0;
    return event;
}

// One full key tap processed by a scratch evaluation between down and up.
smoke_key_tap :: (demo: *Msdf_Demo, input: *Msdf_Input, code: native_input.Key_Code) {
    msdf_input_keyboard_event(demo, input, smoke_key(code, true));
    msdf_gui_evaluate_scratch(demo);
    msdf_input_keyboard_event(demo, input, smoke_key(code, false));
}

smoke_buf_is :: (demo: *Msdf_Demo, expected: string) -> bool {
    if demo.gui.params.text_len != cast(int) expected.count return false;
    for index: 0..expected.count - 1 {
        if demo.gui.params.text_buf[index] != expected.data[index] return false;
    }
    return true;
}

smoke_drag_slider :: (demo: *Msdf_Demo, input: *Msdf_Input, target: *ogpu.Offscreen_Target,
                      rect: Mu.Rect, value: *float64, low, high, step: float64) {
    send :: (demo: *Msdf_Demo, input: *Msdf_Input, rect: Mu.Rect, kind: support.Pointer_Kind,
             percent: s32, button: u32 = 0) -> s32 {
        x := rect.x + rect.w * percent / 100;
        buttons := ifx kind == .UP then 0 else support.POINTER_LEFT;
        msdf_input_pointer_event(demo, input, smoke_pointer(kind, x, rect.y + rect.h / 2, buttons, button),
                                 cast(float) demo.height, true);
        return x;
    }
    msdfcheck(rect.w > 20 && rect.h > 0, "slider track invalid: %", rect);
    if rect.w <= 20 || rect.h <= 0 return;
    _ = send(demo, input, rect, .DOWN, 85);
    for position: s32.[85, 22, 70, -15, 110] {
        x := send(demo, input, rect, .MOVE, position);
        msdfcheck(msdf_demo_update(demo, 0, target) == .DRAWN, "held slider frame was rejected");
        expected := clamp(low + cast(float64) (x - rect.x) * (high - low) / cast(float64) rect.w,
                          low, high);
        msdfcheck(abs(value.* - expected) <= step * 0.51, "slider held at % set % instead of %", position, value.*, expected);
    }
    _ = send(demo, input, rect, .UP, 25, 1);
    msdfcheck(input.owner == .GUI && value.* == high, "middle release interrupted the slider");
    _ = send(demo, input, rect, .MOVE, 40);
    x := send(demo, input, rect, .UP, 52);
    expected := low + cast(float64) (x - rect.x) * (high - low) / cast(float64) rect.w;
    msdfcheck(input.owner == .NONE && abs(value.* - expected) <= step * 0.51,
              "slider release set % instead of %", value.*, expected);
    final := value.*;
    _ = send(demo, input, rect, .MOVE, 10);
    msdfcheck(msdf_demo_update(demo, 0, target) == .DRAWN && value.* == final,
              "slider reacted after release");
    _ = send(demo, input, rect, .DOWN, 20);
    msdfcheck(value.* < final, "slider did not start a fresh drag");
    final = value.*;
    _ = send(demo, input, rect, .MOVE, 95);
    _ = send(demo, input, rect, .LOST_CAPTURE, 95);
    msdfcheck(input.owner == .NONE && value.* == final, "capture loss applied pending slider motion");
}

smoke_check_gui :: (demo: *Msdf_Demo, target: ogpu.Offscreen_Target,
                    instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    input: Msdf_Input;
    defer array_free(input.events);

    // One frame so every recorded rect below is current.
    warm := smoke_render(demo, *target, instance, device, queue, 0);
    array_free(warm);

    pane := demo.gui.pane_rect;
    msdfcheck(pane.w > 0 && pane.x + pane.w <= target.width && pane.y >= 0 && pane.y + pane.h <= target.height,
              "pane rect % does not fit the %x% frame", pane, target.width, target.height);
    msdfcheck(demo.gui.duration_rect.w > 20, "duration slider rect is %", demo.gui.duration_rect);

    params := *demo.gui.params;
    smoke_drag_slider(demo, *input, *target, demo.gui.duration_rect, *params.duration, 0.1, 3.0, 0.05);
    msdfcheck(demo.text.values.uDuration == cast(float) params.duration && demo.text.direction == 1,
              "duration change did not replay with the new duration");
    smoke_drag_slider(demo, *input, *target, demo.gui.stagger_rect, *params.stagger, 0.0, 0.3, 0.002);
    msdfcheck(demo.text.values.uStagger == cast(float) params.stagger && demo.text.direction == 1,
              "stagger change did not replay with the new stagger");
    smoke_drag_slider(demo, *input, *target, demo.gui.scrub_rect, *params.scrub, 0.0, 1.0, 0.001);
    msdfcheck(demo.text.values.uTimeline == cast(float) params.scrub * demo.text.total_duration &&
              demo.text.direction == 0 && demo.text.time == demo.text.values.uTimeline,
              "scrub did not pause and seek");

    msdfcheck(msdf_demo_resize(demo, target.width + 160, target.height), "pane resize failed");
    msdf_gui_evaluate_scratch(demo);
    msdfcheck(demo.gui.pane_rect.x == pane.x + 160, "pane stayed at % instead of following resize", demo.gui.pane_rect.x);
    msdfcheck(msdf_demo_resize(demo, target.width, target.height), "pane resize restore failed");
    msdf_gui_evaluate_scratch(demo);

    for choice: Mu.Rect.[demo.gui.split_rect, demo.gui.mask_rect] {
        menu_x := choice.x + choice.w / 2;
        menu_y := choice.y + choice.h / 2;
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, menu_x, menu_y, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, menu_x, menu_y), 480, true);
        msdfcheck(demo.gui.popup && demo.gui.ctx.root_list.idx == 2,
                  "lines dropdown had % root entries", demo.gui.ctx.root_list.idx);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 20, 20, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, 20, 20), 480, true);
        msdfcheck(!demo.gui.popup, "popup did not dismiss");
    }
    for selection: s32.[0, 2] {
        choice := demo.gui.split_rect;
        x := choice.x + choice.w / 2;
        y := choice.y + choice.h / 2;
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, x, y, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, x, y), 480, true);
        popup := demo.gui.popup;
        msdfcheck(popup != null, "split menu did not reopen");
        if !popup break;
        style := demo.gui.style;
        row := style.size.y + style.padding * 2;
        x = popup.body.x + popup.body.w / 2;
        y = popup.body.y + style.padding + row / 2 + selection * (row + style.spacing);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, x, y, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, x, y), 480, true);
        msdfcheck(!demo.gui.popup && params.split_index == selection && params.mask_index == 3 &&
                  demo.text.values.uStaggerBy == cast(u32) selection,
                  "split choice % gave split %, mask %, popup %, xy %/%, rect %, scroll %",
                  selection, params.split_index, params.mask_index, demo.gui.popup != null,
                  x, y, popup.rect, popup.scroll);
    }

    // Camera press outside the pane orbits; the pane must not steal it.
    camera_before := demo.camera.transform.position;
    msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 40, 430, buttons = 1), 480, true);
    msdf_input_pointer_event(demo, *input, smoke_pointer(.MOVE, 90, 420, buttons = 1), 480, true);
    msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, 90, 420), 480, true);
    stepped := smoke_render(demo, *target, instance, device, queue, 0);
    array_free(stepped);
    moved := camera_moved(demo.camera.transform.position, camera_before);
    msdfcheck(moved, "camera press outside the pane did not orbit (pos % vs %)",
              demo.camera.transform.position, camera_before);

    // Let orbit easing/inertia settle so later camera comparisons are clean.
    for settle: 0..23 {
        settled := smoke_render(demo, *target, instance, device, queue, 0);
        array_free(settled);
    }

    // Wheel over the pane scrolls it instead of dollying the camera.
    camera_before = demo.camera.transform.position;
    pane_cx := pane.x + pane.w / 2;
    pane_cy := pane.y + pane.h / 2;
    wheel := smoke_pointer(.WHEEL, pane_cx, pane_cy);
    wheel.wheel_delta = 120;
    msdf_input_pointer_event(demo, *input, wheel, 480, true);
    stepped = smoke_render(demo, *target, instance, device, queue, 0);
    array_free(stepped);
    // A real dolly moves the camera by a large fraction of its radius;
    // anything at this scale is leftover easing from the earlier drag.
    msdfcheck(!camera_moved_by(demo.camera.transform.position, camera_before, 0.01),
              "wheel over the pane dollied the camera");

    // Wheel outside the pane dollies.
    wheel_out := smoke_pointer(.WHEEL, 60, 60);
    wheel_out.wheel_delta = -120;
    msdf_input_pointer_event(demo, *input, wheel_out, 480, true);
    stepped = smoke_render(demo, *target, instance, device, queue, 0);
    array_free(stepped);
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "wheel outside the pane did not dolly the camera");

    // Expand the look folder from its header, click into the text box,
    // type a character, delete it, type another, and submit with Return.
    look := demo.gui.look_rect;
    msdfcheck(look.w > 0, "look header rect was not recorded");
    if look.w > 0 {
        look_x := look.x + look.w / 2;
        look_y := look.y + look.h / 2;
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, look_x, look_y, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, look_x, look_y), 480, true);
        stepped = smoke_render(demo, *target, instance, device, queue, 0);
        array_free(stepped);
    }

    text_rect := demo.gui.text_rect;
    msdfcheck(text_rect.w > 20, "text box rect % was not recorded (look folder collapsed?)", text_rect);
    if text_rect.w > 20 {
        text_stop(*demo.text);
        text_seek(*demo.text, demo.text.total_duration);
        before_outline := smoke_render(demo, *target, instance, device, queue, 0);
        orange_before := smoke_orange(before_outline, target.width, target.height, pane.x);
        array_free(before_outline);
        smoke_drag_slider(demo, *input, *target, demo.gui.outline_rect, *params.outline, 0.0, 0.12, 0.002);
        after_outline := smoke_render(demo, *target, instance, device, queue, 0);
        orange_after := smoke_orange(after_outline, target.width, target.height, pane.x);
        array_free(after_outline);
        msdfcheck(demo.text.values.uOutline == cast(float) params.outline && text_progress(*demo.text) == 1 &&
                  demo.text.direction == 0 && orange_after > orange_before,
                  "outline drag changed playback or failed to draw orange (% to %)", orange_before, orange_after);

        tx := text_rect.x + text_rect.w / 2;
        ty := text_rect.y + text_rect.h / 2;
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, tx, ty, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, tx, ty), 480, true);

        msdf_input_text_codepoint(demo, *input, cast(u32) #char "x");
        msdf_input_flush_text(demo, *input);
        msdf_input_keyboard_event(demo, *input, smoke_key(.BACKSPACE, true));
        msdf_gui_evaluate_scratch(demo);
        msdf_input_keyboard_event(demo, *input, smoke_key(.BACKSPACE, false));
        msdf_input_text_codepoint(demo, *input, cast(u32) #char "y");
        msdf_input_flush_text(demo, *input);
        msdf_input_keyboard_event(demo, *input, smoke_key(.ENTER, true));
        msdf_gui_evaluate_scratch(demo);

        msdfcheck(demo.text.glyph_count == 11 && demo.gui.params.text_len == 12,
                  "submitted text gave glyphs % buffer % bytes, expected 11 / 12",
                  demo.text.glyph_count, demo.gui.params.text_len);
        msdfcheck(demo.text.direction == 1, "text submit did not replay (direction %)", demo.text.direction);

        builds := demo.text.geometry_builds;
        text_seek(*demo.text, demo.text.total_duration * 0.4);
        timeline := demo.text.time;
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, tx, ty, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, tx, ty), 480, true);
        msdf_input_keyboard_event(demo, *input, smoke_key(.ENTER, true));
        msdf_gui_evaluate_scratch(demo);
        msdfcheck(builds == demo.text.geometry_builds && timeline == demo.text.time,
                  "unchanged Return rebuilt geometry or restarted playback");
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, tx, ty, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, tx, ty), 480, true);
        msdf_input_text_codepoint(demo, *input, cast(u32) #char "z");
        msdf_input_flush_text(demo, *input);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 20, 20, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, 20, 20), 480, true);
        msdfcheck(demo.text.geometry_builds == builds + 1 && demo.text.source == "don't panicyz" &&
                  demo.text.direction == 1 && demo.text.time == 0,
                  "blur did not commit and replay changed text once");

        // Cursor movement: click back in (cursor resets to the end), move
        // Left across "panicyz", insert in the middle, Right twice,
        // Backspace deletes at the cursor, and Left skips a whole UTF-8
        // character before deleting again. Buffer bytes prove positions.
        msdf_input_pointer_event(demo, *input, smoke_pointer(.DOWN, tx, ty, buttons = 1), 480, true);
        msdf_input_pointer_event(demo, *input, smoke_pointer(.UP, tx, ty), 480, true);
        for tap: 0..6 smoke_key_tap(demo, *input, .ARROW_LEFT);
        msdf_input_text_codepoint(demo, *input, cast(u32) #char "x");
        msdf_input_flush_text(demo, *input);
        msdfcheck(smoke_buf_is(demo, "don't xpanicyz"),
                  "Left x7 + insert gave buffer len %, expected 'don't xpanicyz'",
                  demo.gui.params.text_len);

        smoke_key_tap(demo, *input, .ARROW_RIGHT);
        smoke_key_tap(demo, *input, .ARROW_RIGHT);
        smoke_key_tap(demo, *input, .BACKSPACE);
        msdfcheck(smoke_buf_is(demo, "don't xpnicyz"),
                  "Right x2 + Backspace gave buffer len %, expected 'don't xpnicyz'",
                  demo.gui.params.text_len);

        // Insert a two-byte é at the cursor, step Left over both bytes as
        // one character, and Backspace deletes the 'p' before it.
        msdf_input_text_codepoint(demo, *input, 0xE9);
        msdf_input_flush_text(demo, *input);
        msdfcheck(smoke_buf_is(demo, "don't xpénicyz"),
                  "é insert at cursor gave buffer len %, expected 'don't xpénicyz'",
                  demo.gui.params.text_len);
        smoke_key_tap(demo, *input, .ARROW_LEFT);
        smoke_key_tap(demo, *input, .BACKSPACE);
        msdfcheck(smoke_buf_is(demo, "don't xénicyz"),
                  "Left over é + Backspace gave buffer len %, expected 'don't xénicyz'",
                  demo.gui.params.text_len);

        smoke_key_tap(demo, *input, .ENTER);
        msdfcheck(demo.text.glyph_count == 12 && demo.text.direction == 1,
                  "cursor-edited submit gave glyphs % direction %, expected 12 / playing",
                  demo.text.glyph_count, demo.text.direction);

        text_set_text(demo, "don't panic");
        demo.gui.params.text_len = 0;
        for byte, index: "don't panic" demo.gui.params.text_buf[index] = byte;
        demo.gui.params.text_len = 11;
        demo_replay(demo);
    }
}

camera_moved :: (a, b: ogpu.Vec3) -> bool {
    return camera_moved_by(a, b, 0.0001);
}

camera_moved_by :: (a, b: ogpu.Vec3, min_dist_sq: float) -> bool {
    dx := a.x - b.x;
    dy := a.y - b.y;
    dz := a.z - b.z;
    return dx * dx + dy * dy + dz * dz > min_dist_sq;
}

// --- callback failure + suspended + partial init ---

smoke_fail_post_render :: (encoder: WGPUCommandEncoder, color_view: WGPUTextureView,
                           width, height: s32, userdata: *void) -> bool {
    return false;
}

smoke_check_callback_failure :: (demo: *Msdf_Demo, target: ogpu.Offscreen_Target) {
    submits_before := demo.renderer.submits;
    status := ogpu.renderer_render_scene(*demo.renderer, *demo.scene, *demo.camera, *target,
                                         post_render = smoke_fail_post_render);
    msdfcheck(status == .FAILED, "failing post-render gave status %, expected FAILED", cast(s32) status);
    msdfcheck(demo.renderer.submits == submits_before,
              "failing post-render still submitted (% -> %)", submits_before, demo.renderer.submits);

    msdfcheck(msdf_demo_resize(demo, 0, 0), "zero resize failed");
    msdfcheck(msdf_demo_update(demo, 0, *target) == .SUSPENDED, "suspended update did not suspend");
    msdfcheck(msdf_demo_resize(demo, target.width, target.height), "restore resize failed");

    text := *demo.text;
    text_stop(text);
    text_seek(text, text.total_duration * 0.25);
    msdfcheck(msdf_demo_update(demo, 0, *target) == .DRAWN, "paused warm-up did not draw");
    writes := text.uniform_uploads;
    builds := text.geometry_builds;
    passes := demo.renderer.passes;
    submits := demo.renderer.submits;
    overlays := demo.overlay_passes;
    for 1..30 {
        msdfcheck(msdf_demo_update(demo, 0.01, *target) == .DRAWN, "paused frame failed");
    }
    msdfcheck(text.uniform_uploads == writes && text.geometry_builds == builds,
              "30 paused frames issued % uniform writes / % geometry builds",
              text.uniform_uploads - writes, text.geometry_builds - builds);
    msdfcheck(demo.renderer.passes - passes == 30 && demo.overlay_passes - overlays == 30 &&
              demo.renderer.submits - submits == 30 && demo.renderer.presents == 0,
              "unexpected paused frame pass / overlay / submission / presentation counts");
    text.values.uOutline += 0.01;
    msdfcheck(msdf_demo_update(demo, 0, *target) == .DRAWN && text.uniform_uploads == writes + 1,
              "one look change did not upload exactly once");

    text_seek(text, text.total_duration - 0.05);
    text_play(text);
    time := text.time;
    msdfcheck(msdf_demo_update(demo, 0.1, *target) == .DRAWN && text.time == time,
              "first playback frame advanced unexpectedly");
    invalid: ogpu.Offscreen_Target;
    writes = text.uniform_uploads;
    submits = demo.renderer.submits;
    msdfcheck(msdf_demo_update(demo, 0.1, *invalid) == .FAILED && text.time == time &&
              text.values.uTimeline == time && text.direction == 1 && demo.renderer.submits == submits,
              "rejected frame did not restore the complete playhead");
    msdfcheck(text.uniform_uploads == writes + 1, "failed frame did not exercise the cached material upload");
    text_stop(text);
    msdfcheck(msdf_demo_update(demo, 0, *target) == .DRAWN && text.uniform_uploads == writes + 2,
              "rolled-back material was not re-uploaded");
    text_play(text);
    msdfcheck(msdf_demo_update(demo, 0, *target) == .DRAWN &&
              msdf_demo_update(demo, 0.1, *target) == .DRAWN &&
              text.uniform_uploads == writes + 3 && text_progress(text) == 1 && text.direction == 0,
              "animation did not upload and stop at the endpoint");
}

smoke_check_partial_inits :: (device: WGPUDevice, queue: WGPUQueue) {
    bad_shader: Msdf_Demo;
    shader_ok := msdf_demo_init(*bad_shader, .{ device = device, queue = queue, format = .RGBA8Unorm },
                                64, 48, shader_path = "assets/ogpu/msdftext/does-not-exist.wgsl");
    msdfcheck(!shader_ok, "missing shader unexpectedly initialized");
    msdf_demo_deinit(*bad_shader);

    bad_atlas: Msdf_Demo;
    atlas_ok := msdf_demo_init(*bad_atlas, .{ device = device, queue = queue, format = .RGBA8Unorm },
                               64, 48, json_path = "assets/ogpu/msdftext/does-not-exist.json");
    msdfcheck(!atlas_ok, "missing atlas JSON unexpectedly initialized");
    msdf_demo_deinit(*bad_atlas);
}
