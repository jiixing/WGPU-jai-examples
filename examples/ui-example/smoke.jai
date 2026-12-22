// Offscreen ui-example checks. Build with:
//   jaic -import_dir modules examples/ui-example/smoke.jai -exe .build/ui_example_smoke.exe
//
// Drives the production pointer adapter with real MicroUI button events and reads
// back the circle center after each step.
#import "Basic"()(MEMORY_DEBUGGER = true, VISUALIZE_MEMORY_DEBUGGER = false);
#import "Math";
#import "Extensions/WebGPU";
support :: #import "Example_Support";
tgpu :: #import "T_WGPU";
#load "scene.jai";

SMOKE_FORMAT :: WGPUTextureFormat.RGBA8Unorm;

main :: () {
    result := smoke_main();
    report := make_leak_report();
    count, bytes: s64;
    for summary: report.sorted_summaries {
        count += summary.count;
        bytes += summary.bytes;
    }
    if count != 0 {
        log_leak_report(report);
        if result == 0 result = 1;
    }
    print("ui-example smoke memory: % allocations, % bytes leaked\n", count, bytes);
    deinit(*report);
    if result != 0 exit(result);
}

smoke_main :: () -> s32 {
    if !run_smoke() return 1;
    return 0;
}

run_smoke :: () -> bool {
    checks, failures: s64;

    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("ui-example smoke: could not create a WebGPU instance");
        return false;
    }
    defer wgpuInstanceRelease(instance);

    adapter := webgpu_request_adapter(instance);
    if !adapter {
        log_error("ui-example smoke: no GPU adapter");
        return false;
    }
    defer wgpuAdapterRelease(adapter);

    device := webgpu_request_device(instance, adapter);
    if !device {
        log_error("ui-example smoke: could not create a device");
        return false;
    }
    defer wgpuDeviceRelease(device);

    root, root_ok := tgpu.initFromDevice(device);
    if !root_ok return false;
    defer tgpu.destroy(*root);

    scene, scene_ok := ui_example_create_checked(instance, device, *root, SMOKE_FORMAT);
    if !scene_ok return false;
    defer ui_example_release(*scene);

    // Startup: red center, round disk from the shorter side, dark clear outside.
    pixels := smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 1.0, 0.0, 0.0, "startup 640x480");
    array_free(pixels);

    smoke_check_font(*checks, *failures, *scene.ui);

    // Square frame: same radius in both axes away from the panel.
    pixels = smoke_render(instance, device, *root, *scene, 480, 480);
    smoke_check_radius(*checks, *failures, pixels, 480, 480, "square 480x480");
    array_free(pixels);

    // Wide frame: radius follows the shorter (vertical) side, not the width.
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_check_radius(*checks, *failures, pixels, 640, 480, "wide 640x480");
    smoke_check_ui(*checks, *failures, pixels, 640, 480, *scene.ui);
    array_free(pixels);

    smoke_check_color_sliders(*checks, *failures, instance, device, *root, *scene);

    smoke_check_empty_overlay(*checks, *failures, instance, device, *root, *scene);

    smoke_check_rebuilds(*checks, *failures, instance, device, *root, *scene);
    smoke_check_temp_lifetime(*checks, *failures, *scene.ui);

    // Green button: down+up in a single batch switches the next frame to green.
    green_x := scene.ui.green_rect.x + scene.ui.green_rect.w / 2;
    green_y := scene.ui.green_rect.y + scene.ui.green_rect.h / 2;
    smoke_apply(*scene.ui, .[
        smoke_pointer(.DOWN, green_x, green_y),
        smoke_pointer(.UP, green_x, green_y),
    ]);
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 0.0, 1.0, 0.0, "after Green down/up");
    array_free(pixels);

    // Repeating the current selection keeps the same color.
    smoke_apply(*scene.ui, .[
        smoke_pointer(.DOWN, green_x, green_y),
        smoke_pointer(.UP, green_x, green_y),
    ]);
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 0.0, 1.0, 0.0, "after repeated Green");
    array_free(pixels);

    // Press outside, move over Red, release there: the color must not change.
    red_x := scene.ui.red_rect.x + scene.ui.red_rect.w / 2;
    red_y := scene.ui.red_rect.y + scene.ui.red_rect.h / 2;
    smoke_apply(*scene.ui, .[
        smoke_pointer(.DOWN, 500, 400),
        smoke_pointer(.MOVE, red_x, red_y),
        smoke_pointer(.UP, red_x, red_y),
    ]);
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 0.0, 1.0, 0.0, "outside press then move to Red");
    array_free(pixels);

    // Lost capture releases the press; a fresh press on Green still works afterwards.
    smoke_apply(*scene.ui, .[smoke_pointer(.DOWN, red_x, red_y)]);
    smoke_apply(*scene.ui, .[smoke_pointer(.LOST_CAPTURE, red_x, red_y)]);
    smoke_apply(*scene.ui, .[
        smoke_pointer(.DOWN, green_x, green_y),
        smoke_pointer(.UP, green_x, green_y),
    ]);
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 0.0, 1.0, 0.0, "fresh Green press after lost capture");
    array_free(pixels);

    // And Red through the same adapter path, for symmetry.
    smoke_apply(*scene.ui, .[
        smoke_pointer(.DOWN, red_x, red_y),
        smoke_pointer(.UP, red_x, red_y),
    ]);
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 1.0, 0.0, 0.0, "after Red down/up");
    array_free(pixels);

    // Warm frames reuse the face and glyph cache: no new glyphs, no dirty atlas.
    glyphs_before := scene.ui.renderer.font.glyphs.count;
    pixels = smoke_render(instance, device, *root, *scene, 640, 480);
    smoke_expect_frame(*checks, *failures, pixels, 640, 480, 1.0, 0.0, 0.0, "warm frame");
    array_free(pixels);
    smoke_check(*checks, *failures, scene.ui.renderer.font.glyphs.count == glyphs_before && !scene.ui.renderer.font.dirty,
                "warm frame rasterized % new glyphs, dirty %", scene.ui.renderer.font.glyphs.count - glyphs_before, scene.ui.renderer.font.dirty);

    smoke_check_second_renderer(*checks, *failures, instance, device, *root, *scene.ui);
    smoke_check_negative_pitch(*checks, *failures);
    smoke_check_atlas_atomic(*checks, *failures);
    smoke_check_failed_creation(*checks, *failures, instance, device, *root);
    smoke_check_glyph_pixels(*checks, *failures, instance, device, *root);
    smoke_check_icons(*checks, *failures, instance, device, *root);
    smoke_check_ui_lifecycle(*checks, *failures, *root, scene.format);
    smoke_check_window_controls(*checks, *failures, *root, scene.format);

    print("ui-example smoke: % checks, % failed\n", checks, failures);
    return failures == 0;
}

smoke_pointer :: (kind: support.Pointer_Kind, x, y: s32) -> support.Pointer_Event {
    return .{
        kind = kind,
        source = .MOUSE,
        x = cast(float) x,
        y = cast(float) y,
        button = 0,
    };
}

smoke_apply :: (ui: *Ui_State, events: [] support.Pointer_Event) {
    // Event-only evaluations carry their own scratch marks, so no caller
    // reset is needed (or wanted: it would hide a lifetime leak).
    ui_apply_events(ui, events);
}

// A heap context with its own copy of the default style, as a UI consumer
// builds it. Release any renderer before freeing the pair.
smoke_ui_context :: () -> ctx: *Mu.Context, style: *Mu.Style, success: bool {
    ctx = New(Mu.Context);
    if !ctx return null, null, false;

    style = New(Mu.Style);
    if !style {
        free(ctx);
        return null, null, false;
    }

    style.* = ctx.style.*;
    ctx.style = style;
    return ctx, style, true;
}

smoke_free_ui_context :: (ctx: *Mu.Context, style: *Mu.Style) {
    free(ctx);
    free(style);
}

smoke_render :: (instance: WGPUInstance, device: WGPUDevice, root: *tgpu.Root,
                scene: *Ui_Example_Scene, width, height: s32) -> [] u8 {
    texture, texture_ok := smoke_texture(device, width, height);
    if !texture_ok return .[];
    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);
    if !view return .[];
    defer wgpuTextureViewRelease(view);

    wgpuDevicePushErrorScope(device, .Validation);
    outcome := ui_example_render(root, scene, width, height, view = view);
    error_type, message := webgpu_pop_error_scope(instance, device);
    if outcome != .Drawn || error_type != .NoError {
        log_error("ui-example smoke: render % x % gave % / % %", width, height, outcome, error_type, message);
        return .[];
    }

    return webgpu_read_texture(instance, device, root.queue, texture, width, height);
}

smoke_texture :: (device: WGPUDevice, width, height: s32) -> texture: WGPUTexture, success: bool {
    desc: WGPUTextureDescriptor;
    desc.label = to_string_view("ui-example offscreen");
    desc.usage = .RenderAttachment | .CopySrc;
    desc.dimension = ._2D;
    desc.size = .{ width = cast(u32) width, height = cast(u32) height, depthOrArrayLayers = 1 };
    desc.format = SMOKE_FORMAT;
    desc.mipLevelCount = 1;
    desc.sampleCount = 1;

    texture = wgpuDeviceCreateTexture(device, *desc);
    if !texture return null, false;
    return texture, true;
}

smoke_pixel :: (pixels: [] u8, width, x, y: s32) -> [4] s32 {
    base := (cast(s64) y * cast(s64) width + cast(s64) x) * 4;
    return .[cast(s32) pixels[base], cast(s32) pixels[base + 1],
              cast(s32) pixels[base + 2], cast(s32) pixels[base + 3]];
}

smoke_check :: (checks: *s64, failures: *s64, ok: bool, message: string, args: ..Any) {
    checks.* += 1;
    if ok return;
    failures.* += 1;
    print("FAIL: %\n", tprint(message, ..args));
}

smoke_near :: (value, expected, tolerance: s32) -> bool {
    return abs(value - expected) <= tolerance;
}

smoke_color_ok :: (pixel: [4] s32, r, g, b: float) -> bool {
    return smoke_near(pixel[0], cast(s32) (r * 255.0), 4) &&
           smoke_near(pixel[1], cast(s32) (g * 255.0), 4) &&
           smoke_near(pixel[2], cast(s32) (b * 255.0), 4);
}

smoke_expect_frame :: (checks: *s64, failures: *s64, pixels: [] u8, width, height: s32,
                       r, g, b: float, label: string) {
    smoke_check(checks, failures, pixels.count == width * height * 4,
                "%: frame has % bytes", label, pixels.count);
    if pixels.count != width * height * 4 return;

    center := smoke_pixel(pixels, width, width / 2, height / 2);
    smoke_check(checks, failures, smoke_color_ok(center, r, g, b),
                "%: center is (%, %, %), expected about (%, %, %)",
                label, center[0], center[1], center[2], cast(s32) (r * 255.0), cast(s32) (g * 255.0), cast(s32) (b * 255.0));

    corner := smoke_pixel(pixels, width, width - 3, height - 3);
    smoke_check(checks, failures, smoke_color_ok(corner, 0.05, 0.05, 0.08),
                "%: clear corner is (%, %, %)", label, corner[0], corner[1], corner[2]);
}

// Samples just inside/outside the expected radius on both axes, away from the panel
// (all samples sit at or below the vertical center or on the horizontal axis).
smoke_check_radius :: (checks: *s64, failures: *s64, pixels: [] u8, width, height: s32, label: string) {
    smoke_check(checks, failures, pixels.count == width * height * 4,
                "%: frame has % bytes", label, pixels.count);
    if pixels.count != width * height * 4 return;

    cx := width / 2;
    cy := height / 2;
    radius := min(width, height) / 4;
    inside := radius - 4;
    outside := radius + 4;

    left_in := smoke_pixel(pixels, width, cx - inside, cy);
    right_in := smoke_pixel(pixels, width, cx + inside, cy);
    bottom_in := smoke_pixel(pixels, width, cx, cy + inside);
    left_out := smoke_pixel(pixels, width, cx - outside, cy);
    right_out := smoke_pixel(pixels, width, cx + outside, cy);
    bottom_out := smoke_pixel(pixels, width, cx, cy + outside);

    smoke_check(checks, failures, smoke_color_ok(left_in, 1.0, 0.0, 0.0), "%: left inside is (%, %, %)", label, left_in[0], left_in[1], left_in[2]);
    smoke_check(checks, failures, smoke_color_ok(right_in, 1.0, 0.0, 0.0), "%: right inside is (%, %, %)", label, right_in[0], right_in[1], right_in[2]);
    smoke_check(checks, failures, smoke_color_ok(bottom_in, 1.0, 0.0, 0.0), "%: bottom inside is (%, %, %)", label, bottom_in[0], bottom_in[1], bottom_in[2]);
    smoke_check(checks, failures, smoke_color_ok(left_out, 0.05, 0.05, 0.08), "%: left outside is (%, %, %)", label, left_out[0], left_out[1], left_out[2]);
    smoke_check(checks, failures, smoke_color_ok(right_out, 0.05, 0.05, 0.08), "%: right outside is (%, %, %)", label, right_out[0], right_out[1], right_out[2]);
    smoke_check(checks, failures, smoke_color_ok(bottom_out, 0.05, 0.05, 0.08), "%: bottom outside is (%, %, %)", label, bottom_out[0], bottom_out[1], bottom_out[2]);
}

// Button fills, button labels and the panel boundary (clipped window background)
// on the same frame as the circle. A failed readback or out-of-frame rects fail
// as assertions here instead of indexing an empty slice below.
smoke_check_ui :: (checks: *s64, failures: *s64, pixels: [] u8, width, height: s32, ui: *Ui_State) {
    smoke_check(checks, failures, pixels.count == width * height * 4,
                "ui check frame has % bytes, expected %", pixels.count, width * height * 4);
    if pixels.count != width * height * 4 return;

    smoke_check(checks, failures, ui.rects_valid, "button rects were not recorded");
    if !ui.rects_valid return;

    red := ui.red_rect;
    green := ui.green_rect;

    bounds_ok := red.x >= 3 && red.y >= 0 && red.x + red.w <= width && red.y + red.h <= height &&
                 green.x >= 0 && green.y >= 0 && green.x + green.w + 40 < width && green.y + green.h <= height;
    smoke_check(checks, failures, bounds_ok, "button rects do not fit a %x% frame", width, height);
    if !bounds_ok return;
    smoke_check(checks, failures, red.w > 0 && green.w > 0 && green.x > red.x + red.w - 8,
                "buttons are % (x %) and % (x %)", red.w, red.x, green.w, green.x);

    red_fill := smoke_pixel(pixels, width, red.x + 4, red.y + 4);
    smoke_check(checks, failures, red_fill[0] > 150 && red_fill[1] < 90 && red_fill[2] < 90,
                "red button fill at +4,+4 is (%, %, %)", red_fill[0], red_fill[1], red_fill[2]);

    green_fill := smoke_pixel(pixels, width, green.x + green.w - 5, green.y + 4);
    smoke_check(checks, failures, green_fill[1] > 120 && green_fill[0] < 90 && green_fill[2] < 90,
                "green button fill is (%, %, %)", green_fill[0], green_fill[1], green_fill[2]);

    // The Red label is white text somewhere inside the button.
    found_label := false;
    for y: red.y..red.y + red.h - 1 {
        for x: red.x..red.x + red.w - 1 {
            p := smoke_pixel(pixels, width, x, y);
            if p[0] > 180 && p[1] > 180 && p[2] > 180 found_label = true;
        }
    }
    smoke_check(checks, failures, found_label, "no white Red label pixels inside the red button");

    // Just left of the red button the panel background (grey) shows, not button fill:
    // the button rect is clipped to its layout slot inside the window body.
    beside := smoke_pixel(pixels, width, red.x - 3, red.y + 4);
    smoke_check(checks, failures, beside[0] > 30 && beside[0] < 90 && beside[1] > 30 && beside[1] < 90,
                "pixel beside red button is (%, %, %), expected panel grey", beside[0], beside[1], beside[2]);

    // Well past the panel's right edge (window ends 31px right of the green button)
    // the clear color shows.
    panel_right := smoke_pixel(pixels, width, green.x + green.w + 40, green.y + 4);
    smoke_check(checks, failures, smoke_color_ok(panel_right, 0.05, 0.05, 0.08),
                "pixel past panel edge is (%, %, %), expected clear", panel_right[0], panel_right[1], panel_right[2]);

    // The title bar's close icon: the two bars cross at its center, while the
    // corners stay title-bar grey (not a solid block).
    title_height := ui.style.title_height;
    close_x := ui.window_rect.x + ui.window_rect.w - title_height;
    close_y := ui.window_rect.y;
    close_center := smoke_pixel(pixels, width, close_x + title_height / 2, close_y + title_height / 2);
    smoke_check(checks, failures, close_center[0] > 180 && close_center[1] > 180 && close_center[2] > 180,
                "close icon center is (%, %, %), expected title text", close_center[0], close_center[1], close_center[2]);

    close_corner := smoke_pixel(pixels, width, close_x + 3, close_y + 3);
    smoke_check(checks, failures, close_corner[0] < 60 && close_corner[1] < 60 && close_corner[2] < 60,
                "close icon corner is (%, %, %), expected title-bar grey", close_corner[0], close_corner[1], close_corner[2]);
}

smoke_swatch_ok :: (pixels: [] u8, width: s32, ui: *Ui_State, r, g, b: float) -> bool {
    swatch := ui.swatch_rect;
    if swatch.w <= 0 || swatch.h <= 0 return false;
    x := swatch.x + swatch.w / 2;
    y := swatch.y + swatch.h / 2;
    if x < 0 || x >= width || y < 0 || y >= pixels.count / (cast(s64) width * 4) return false;
    center := smoke_pixel(pixels, width, x, y);
    return smoke_color_ok(center, r, g, b);
}

// RGBA slider row: the button presets are reflected in the sliders and the
// swatch, dragging a channel fine-tunes the circle color, and clicking a
// preset afterwards resets the fine-tuned values. Leaves Red selected.
smoke_check_color_sliders :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                              root: *tgpu.Root, scene: *Ui_Example_Scene) {
    ui := *scene.ui;
    win := ui.window_rect;

    rects_ok := ui.swatch_rect.w > 0 && ui.swatch_rect.h > 0;
    for rect: ui.slider_rects {
        rects_ok &= rect.w > 0 && rect.h > 0 && rect.x >= win.x && rect.y >= win.y &&
                  rect.x + rect.w <= win.x + win.w && rect.y + rect.h <= win.y + win.h;
    }
    smoke_check(checks, failures, rects_ok, "slider/swatch rects (% %) do not fit the window rect %",
                ui.slider_rects[0].w, ui.swatch_rect.w, win);

    smoke_check(checks, failures, ui.color.r == 255 && ui.color.g == 0 && ui.color.b == 0 && ui.color.a == 255,
                "startup color is (%, %, %, %), expected Red preset", ui.color.r, ui.color.g, ui.color.b, ui.color.a);

    pixels := smoke_render(instance, device, root, scene, 640, 480);
    smoke_check(checks, failures, smoke_swatch_ok(pixels, 640, ui, 1.0, 0.0, 0.0),
                "swatch does not show the Red preset at startup");
    array_free(pixels);

    // Press R, then render between moves while it stays held. The current
    // position should reach both the widget and circle in each frame.
    red_slider := ui.slider_rects[0];
    drag_x := red_slider.x + (red_slider.w * 3) / 4;
    drag_y := red_slider.y + red_slider.h / 2;
    smoke_apply(ui, .[smoke_pointer(.DOWN, drag_x, drag_y)]);
    expected_r := ((drag_x - red_slider.x) * 255) / red_slider.w;
    fine_ok := smoke_near(cast(s32) ui.color.r, expected_r, 2) &&
               ui.color.g == 0 && ui.color.b == 0 && ui.color.a == 255;
    smoke_check(checks, failures, fine_ok, "R drag to x % gave color (%, %, %, %), expected r %",
                drag_x, ui.color.r, ui.color.g, ui.color.b, ui.color.a, expected_r);

    fine_r := (cast(float32) ui.color.r) / 255.0;
    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, fine_r, 0.0, 0.0, "after R slider press");
    smoke_check(checks, failures, smoke_swatch_ok(pixels, 640, ui, fine_r, 0.0, 0.0),
                "swatch does not follow the fine-tuned color");
    array_free(pixels);

    for fraction: s32.[1, 2] {
        move_x := red_slider.x + (red_slider.w * fraction) / 4;
        smoke_apply(ui, .[smoke_pointer(.MOVE, move_x, drag_y)]);
        pixels = smoke_render(instance, device, root, scene, 640, 480);
        expected := ((move_x - red_slider.x) * 255) / red_slider.w;
        smoke_check(checks, failures, smoke_near(cast(s32) ui.color.r, expected, 2) &&
                    ui.color.g == 0 && ui.color.b == 0 && ui.color.a == 255,
                    "held R slider at x % set RGBA to (%, %, %, %), expected r %",
                    move_x, ui.color.r, ui.color.g, ui.color.b, ui.color.a, expected);
        fine_r = cast(float32) ui.color.r / 255.0;
        smoke_expect_frame(checks, failures, pixels, 640, 480, fine_r, 0.0, 0.0, "while moving R slider");
        smoke_check(checks, failures, smoke_swatch_ok(pixels, 640, ui, fine_r, 0.0, 0.0),
                    "swatch does not track the held R slider");
        array_free(pixels);
    }

    // A fast drag can move and release between two renders. The release
    // position is still the endpoint, even outside the slider's bounds.
    smoke_apply(ui, .[
        smoke_pointer(.MOVE, drag_x, drag_y),
        smoke_pointer(.UP, red_slider.x + red_slider.w + 4, drag_y),
        smoke_pointer(.MOVE, red_slider.x, drag_y),
    ]);
    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_check(checks, failures, ui.color.r == 255, "R slider endpoint was %", ui.color.r);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 1.0, 0.0, 0.0, "after releasing R slider");
    array_free(pixels);

    alpha_slider := ui.slider_rects[3];
    alpha_y := alpha_slider.y + alpha_slider.h / 2;
    smoke_apply(ui, .[smoke_pointer(.DOWN, alpha_slider.x + alpha_slider.w / 2, alpha_y)]);
    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_check(checks, failures, smoke_near(cast(s32) ui.color.a, 128, 4),
                "alpha slider midpoint was %", ui.color.a);
    opacity := cast(float32) ui.color.a / 255.0;
    background := 1.0 - opacity;
    smoke_expect_frame(checks, failures, pixels, 640, 480, opacity + 0.05 * background, 0.05 * background,
                       0.08 * background, "with alpha slider held at midpoint");
    array_free(pixels);

    smoke_apply(ui, .[smoke_pointer(.UP, alpha_slider.x, alpha_y)]);
    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_check(checks, failures, ui.color.a == 0, "alpha slider endpoint was %", ui.color.a);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 0.05, 0.05, 0.08, "with zero circle alpha");
    array_free(pixels);

    // Clicking Green resets the sliders to the Green preset.
    green_x := ui.green_rect.x + ui.green_rect.w / 2;
    green_y := ui.green_rect.y + ui.green_rect.h / 2;
    smoke_apply(ui, .[
        smoke_pointer(.DOWN, green_x, green_y),
        smoke_pointer(.UP, green_x, green_y),
    ]);
    smoke_check(checks, failures, ui.color.r == 0 && ui.color.g == 255 && ui.color.b == 0 && ui.color.a == 255,
                "Green click gave color (%, %, %, %), expected Green preset", ui.color.r, ui.color.g, ui.color.b, ui.color.a);

    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 0.0, 1.0, 0.0, "after Green click following drag");
    smoke_check(checks, failures, smoke_swatch_ok(pixels, 640, ui, 0.0, 1.0, 0.0),
                "swatch does not reset to Green with the preset");
    array_free(pixels);

    red_x := ui.red_rect.x + ui.red_rect.w / 2;
    red_y := ui.red_rect.y + ui.red_rect.h / 2;
    smoke_apply(ui, .[
        smoke_pointer(.DOWN, red_x, red_y),
        smoke_pointer(.UP, red_x, red_y),
    ]);
    smoke_check(checks, failures, ui.color.r == 255 && ui.color.g == 0 && ui.color.b == 0 && ui.color.a == 255,
                "Red click gave color (%, %, %, %), expected Red preset", ui.color.r, ui.color.g, ui.color.b, ui.color.a);

    // Render the restore so the GPU uniform matches the state again: the
    // empty-overlay check draws the circle state directly, bypassing sync.
    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 1.0, 0.0, 0.0, "after Red restore");
    array_free(pixels);
}

// Glyph metrics for the labels the example draws, plus space, a descender, a
// present non-ASCII letter, and the replacement fallback for a missing code
// point and for malformed UTF-8.
smoke_check_font :: (checks: *s64, failures: *s64, ui: *Ui_State) {
    font := *ui.renderer.font;

    red_glyph := mui.resolve_glyph(font, cast(u32) #char "R");
    smoke_check(checks, failures, red_glyph.advance > 0 && red_glyph.w > 0 && red_glyph.h > 0,
                "'R' glyph advance/area (%/%x%)", red_glyph.advance, red_glyph.w, red_glyph.h);

    space := mui.resolve_glyph(font, cast(u32) #char " ");
    smoke_check(checks, failures, space.advance > 0 && space.w == 0 && space.h == 0,
                "space glyph advance/area (%/%x%)", space.advance, space.w, space.h);

    descender := mui.resolve_glyph(font, cast(u32) #char "g");
    smoke_check(checks, failures, descender.w > 0 && descender.top < font.ascent,
                "'g' top % vs ascent %", descender.top, font.ascent);

    present := mui.resolve_glyph(font, 0x00E9);
    smoke_check(checks, failures, present.index != font.replacement_index && present.w > 0,
                "U+00E9 unexpectedly fell back to the replacement glyph");

    missing := mui.resolve_glyph(font, 0x4E2D);
    smoke_check(checks, failures, missing.index == font.replacement_index && missing.x == font.replacement.x && missing.y == font.replacement.y,
                "missing code point did not resolve to the preloaded replacement");

    handle := cast(Mu.Font) font;
    measured := mui.text_width(handle, "Red");
    summed := mui.resolve_glyph(font, cast(u32) #char "R").advance +
              mui.resolve_glyph(font, cast(u32) #char "e").advance +
              mui.resolve_glyph(font, cast(u32) #char "d").advance;
    smoke_check(checks, failures, measured == summed, "text_width(Red) % != sum of advances %", measured, summed);

    replacement_advance := mui.resolve_glyph(font, mui.REPLACEMENT_CODEPOINT).advance;
    bad_width := mui.text_width(handle, "\xff");
    smoke_check(checks, failures, bad_width == replacement_advance,
                "malformed byte width % != replacement advance %", bad_width, replacement_advance);

    smoke_check(checks, failures, cast(s32) mui.text_height(handle) == font.line_height && font.line_height > 0,
                "text_height % != line height %", mui.text_height(handle), font.line_height);

    // Font-size API: the example runs at UI_FONT_PIXEL_SIZE; an invalid size
    // is rejected, a larger size discards the glyph cache and grows the line
    // box, and restoring returns both (the local font copy above is stale
    // after a resize, so read the renderer's font directly).
    line_before := ui.renderer.font.line_height;
    smoke_check(checks, failures, ui.renderer.font.pixel_size == UI_FONT_PIXEL_SIZE,
                "example font pixel size % != %", ui.renderer.font.pixel_size, UI_FONT_PIXEL_SIZE);
    rejected := mui.set_font_pixel_size(ui.renderer, 0);
    smoke_check(checks, failures, !rejected && ui.renderer.font.pixel_size == UI_FONT_PIXEL_SIZE,
                "size 0 not rejected cleanly (pixel size %)", ui.renderer.font.pixel_size);
    resized := mui.set_font_pixel_size(ui.renderer, UI_FONT_PIXEL_SIZE + 4);
    smoke_check(checks, failures, resized && ui.renderer.font.pixel_size == UI_FONT_PIXEL_SIZE + 4 &&
                ui.renderer.font.line_height > line_before && ui.renderer.font.glyphs.count == 1 && ui.renderer.font.dirty,
                "resize to % gave pixel size % line height % glyphs % dirty %", UI_FONT_PIXEL_SIZE + 4,
                ui.renderer.font.pixel_size, ui.renderer.font.line_height, ui.renderer.font.glyphs.count, ui.renderer.font.dirty);
    restored := mui.set_font_pixel_size(ui.renderer, UI_FONT_PIXEL_SIZE);
    smoke_check(checks, failures, restored && ui.renderer.font.pixel_size == UI_FONT_PIXEL_SIZE &&
                ui.renderer.font.line_height == line_before,
                "restore to % gave pixel size % line height %", UI_FONT_PIXEL_SIZE,
                ui.renderer.font.pixel_size, ui.renderer.font.line_height);
}

// A rebuild to a depth format as a colour target must fail and leave the
// previous valid scene (format included) drawing; a real format round trip
// must succeed and restore it.
smoke_check_rebuilds :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                        root: *tgpu.Root, scene: *Ui_Example_Scene) {
    rebuilt := ui_example_rebuild_checked(instance, device, root, scene, .Depth24Plus);
    smoke_check(checks, failures, !rebuilt, "rebuild to Depth24Plus unexpectedly succeeded");
    smoke_check(checks, failures, scene.format == SMOKE_FORMAT, "failed rebuild changed the scene format to %", scene.format);

    pixels := smoke_render(instance, device, root, scene, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 1.0, 0.0, 0.0, "after failed rebuild");
    array_free(pixels);

    rebuilt = ui_example_rebuild_checked(instance, device, root, scene, .BGRA8Unorm);
    smoke_check(checks, failures, rebuilt && scene.format == .BGRA8Unorm, "rebuild to BGRA8Unorm failed");

    rebuilt = ui_example_rebuild_checked(instance, device, root, scene, SMOKE_FORMAT);
    smoke_check(checks, failures, rebuilt && scene.format == SMOKE_FORMAT, "rebuild back to RGBA8Unorm failed");

    pixels = smoke_render(instance, device, root, scene, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 1.0, 0.0, 0.0, "after successful rebuild");
    array_free(pixels);
}

// 100 event-only input batches without a draw must leave temporary storage
// where the loop started (each evaluation owns a scratch mark).
smoke_check_temp_lifetime :: (checks: *s64, failures: *s64, ui: *Ui_State) {
    smoke_check(checks, failures, ui.rects_valid, "button rects were not recorded before the temp lifetime check");
    if !ui.rects_valid return;

    x := ui.red_rect.x + ui.red_rect.w / 2;
    y := ui.red_rect.y + ui.red_rect.h / 2;

    events: [..] support.Pointer_Event;
    defer array_free(events);
    mark_before := get_temporary_storage_mark();

    for iter: 0..99 {
        events.count = 0;
        array_add(*events, smoke_pointer(.DOWN, x, y));
        array_add(*events, smoke_pointer(.UP, x, y));
        ui_apply_events(ui, events);
    }

    mark_after := get_temporary_storage_mark();
    smoke_check(checks, failures, mark_after.total_bytes_occupied == mark_before.total_bytes_occupied &&
                                  mark_after.current_page_bytes_occupied == mark_before.current_page_bytes_occupied,
                "100 event-only batches retained temp bytes (% -> %)", mark_before.total_bytes_occupied, mark_after.total_bytes_occupied);
}

// A second renderer/context pair driven alternately catches stale context
// or font pointers, and the shared module draws a plain offscreen frame
// with a partially clipped window and no circle shader involved.
smoke_check_second_renderer :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                                root: *tgpu.Root, first_ui: *Ui_State) {
    // The fixture drives its own context and restores the caller's on every
    // path, including the early returns below.
    prior_context := context.mu_ctx;
    defer context.mu_ctx = prior_context;

    ctx2, style2, pair_ok := smoke_ui_context();
    smoke_check(checks, failures, pair_ok, "could not allocate the second context/style");
    if !pair_ok return;
    defer smoke_free_ui_context(ctx2, style2);

    missing, missing_ok := mui.create_renderer_with_shader(root, ctx2, SMOKE_FORMAT, "assets/microui/does-not-exist.wgsl");
    smoke_check(checks, failures, !missing_ok && missing == null, "missing UI shader unexpectedly succeeded (see log for its path)");

    renderer2, ok2 := mui.create_renderer(root, ctx2, SMOKE_FORMAT);
    smoke_check(checks, failures, ok2, "second renderer creation failed");
    if !ok2 return;
    defer mui.release_renderer(renderer2);

    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    context.mu_ctx = ctx2;
    Mu.begin();
    if Mu.begin_window("Clip", .{ 296, 12, 120, 84 }, .NOTITLE | .NORESIZE | .NOSCROLL) {
        Mu.layout_row(.[-1], 24);
        Mu.label("Color");
        Mu.end_window();
    }
    Mu.end();

    texture, texture_ok := smoke_texture(device, 320, 240);
    smoke_check(checks, failures, texture_ok, "could not create the second-renderer offscreen texture");
    if !texture_ok return;
    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);
    if !view {
        smoke_check(checks, failures, false, "could not create the second-renderer view");
        return;
    }
    defer wgpuTextureViewRelease(view);

    attachment: tgpu.Color_Attachment;
    attachment.view = view;
    attachment.clear_value = UI_CLEAR;

    // The first UI stays the caller's context; mui.frame must preserve it.
    context.mu_ctx = first_ui.ctx;
    draw2, count2, frame_ok := mui.frame(renderer2, 320, 240, attachment);
    smoke_check(checks, failures, context.mu_ctx == first_ui.ctx, "mui.frame replaced the caller's MicroUI context");
    smoke_check(checks, failures, frame_ok && count2 > 0, "second renderer frame failed (% vertices)", count2);
    if !frame_ok return;

    wgpuDevicePushErrorScope(device, .Validation);
    outcome := tgpu.drawMany(.[tgpu.frameDraw(draw2, count2)]);
    error_type, message := webgpu_pop_error_scope(instance, device);
    smoke_check(checks, failures, outcome == .Drawn && error_type == .NoError,
                "second renderer draw gave % / % %", outcome, error_type, message);
    if outcome != .Drawn return;

    pixels := webgpu_read_texture(instance, device, root.queue, texture, 320, 240);
    smoke_check(checks, failures, pixels.count == 320 * 240 * 4, "second renderer frame has % bytes", pixels.count);
    if pixels.count != 320 * 240 * 4 {
        array_free(pixels);
        return;
    }

    // The window runs off the right edge: UI pixels survive up to the
    // drawable boundary and the clipped remainder validates away.
    found := false;
    for y: 12..95 {
        for x: 296..319 {
            p := smoke_pixel(pixels, 320, cast(s32) x, cast(s32) y);
            if !smoke_color_ok(p, 0.05, 0.05, 0.08) found = true;
        }
    }
    smoke_check(checks, failures, found, "no UI pixels in the partially clipped window strip");

    array_free(pixels);
}

// FreeType signed pitch: rows stored bottom-up (pitch -3) copy top-down.
smoke_check_negative_pitch :: (checks: *s64, failures: *s64) {
    source: [9] u8 = .[7, 8, 9, 4, 5, 6, 1, 2, 3];
    destination: [36] u8;

    mui.atlas_copy_coverage(source.data + 6, -3, 3, 3, destination.data, 12);

    expected: [9] u8 = .[1, 2, 3, 4, 5, 6, 7, 8, 9];
    ok := true;
    for row: 0..2 {
        for col: 0..2 {
            if destination[(row * 3 + col) * 4 + 3] != expected[row * 3 + col] ok = false;
        }
    }
    smoke_check(checks, failures, ok, "negative-pitch coverage rows copied in the wrong order");
}

// A failed placement must leave the shelf cursor, page pixels and dirty flag
// alone so the next smaller glyph still packs into the same shelf.
smoke_check_atlas_atomic :: (checks: *s64, failures: *s64) {
    font: mui.Font;
    if !mui.font_init(*font) {
        smoke_check(checks, failures, false, "could not create a font for the atlas placement check");
        return;
    }
    defer mui.font_release(*font);

    font.shelf_x = 0;
    font.shelf_y = 500;
    font.shelf_height = 12;

    saved_pixels: [..] u8;
    array_resize(*saved_pixels, font.pixels.count);
    for byte: font.pixels saved_pixels[it_index] = byte;
    defer array_free(saved_pixels);

    dirty_before := font.dirty;
    rejected := mui.resolve_glyph(*font, cast(u32) #char "R");
    smoke_check(checks, failures, font.exhausted && rejected.index == font.replacement_index,
                "'R' did not fall back when the shelf at row 500 was full (exhausted %)", font.exhausted);
    smoke_check(checks, failures,
                font.shelf_x == 0 && font.shelf_y == 500 && font.shelf_height == 12 && font.dirty == dirty_before,
                "failed placement moved the shelf to (% / % / %) dirty %",
                font.shelf_x, font.shelf_y, font.shelf_height, font.dirty);
    smoke_check(checks, failures, smoke_bytes_equal(font.pixels, saved_pixels),
                "failed placement changed the atlas page");

    packed := mui.resolve_glyph(*font, cast(u32) #char "-");
    smoke_check(checks, failures, packed.index != font.replacement_index && packed.w > 0 && packed.h > 0,
                "'-' did not pack into the preserved shelf (%x%)", packed.w, packed.h);
    smoke_check(checks, failures, packed.x == 1 && packed.y == 501 && font.shelf_x == packed.w + 2,
                "'-' placed at (%, %), shelf x %", packed.x, packed.y, font.shelf_x);
}

// The README creation sequence with an invalid colour format: the native scope
// reports the rejection, the candidate is released, and the borrowed context
// and style keep their prior callbacks and font.
smoke_check_failed_creation :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                                root: *tgpu.Root) {
    ctx, style, pair_ok := smoke_ui_context();
    smoke_check(checks, failures, pair_ok, "could not allocate the creation-check context/style");
    if !pair_ok return;
    defer smoke_free_ui_context(ctx, style);

    ctx.text_width = smoke_prior_width;
    ctx.text_height = smoke_prior_height;

    #if tgpu.LEDGER_DEBUG live_before := tgpu.rootLiveCount(root);

    wgpuDevicePushErrorScope(device, .Validation);
    renderer, created := mui.create_renderer(root, ctx, .Depth24Plus);
    error_type, message := webgpu_pop_error_scope(instance, device);
    mui.release_renderer(renderer);

    smoke_check(checks, failures, error_type != .NoError,
                "creating with .Depth24Plus reported no native validation error (created %, % %)",
                created, error_type, message);
    #if tgpu.LEDGER_DEBUG
        smoke_check(checks, failures, tgpu.rootLiveCount(root) == live_before,
                    "failed renderer creation left % live records, expected %",
                    tgpu.rootLiveCount(root), live_before);
    smoke_check(checks, failures, ctx.text_width(null, "") == -7 && ctx.text_height(null) == -9,
                "failed creation did not restore the prior text callbacks");
    smoke_check(checks, failures, style.font == null, "failed creation did not restore the prior style font");
}

// The atlas-dependent pixels: one known glyph in white over an opaque black
// clear, sampled at zero, intermediate and full coverage, then the same glyph
// through a clip boundary that cuts between two of its texels.
GLYPH_FIXTURE_TEXT :: "R";
GLYPH_FIXTURE_POS :: Mu.Vec2.{ 40, 40 };
GLYPH_FIXTURE_CLEAR :: WGPUColor.{ 0.0, 0.0, 0.0, 1.0 };

smoke_check_glyph_pixels :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                             root: *tgpu.Root) {
    ctx, style, pair_ok := smoke_ui_context();
    smoke_check(checks, failures, pair_ok, "could not allocate the glyph fixture context/style");
    if !pair_ok return;
    defer smoke_free_ui_context(ctx, style);

    renderer, created := mui.create_renderer(root, ctx, SMOKE_FORMAT);
    smoke_check(checks, failures, created, "glyph fixture renderer creation failed");
    if !created return;
    defer mui.release_renderer(renderer);

    font := *renderer.font;
    glyph := mui.resolve_glyph(*renderer.font, cast(u32) #char "R");
    smoke_check(checks, failures, glyph.w > 0 && glyph.h > 0, "'R' has no bitmap (%x%)", glyph.w, glyph.h);
    if glyph.w <= 0 || glyph.h <= 0 return;

    // Screen rectangle of the glyph quad, following push_text's placement.
    gx := GLYPH_FIXTURE_POS.x + glyph.left;
    gy := GLYPH_FIXTURE_POS.y + font.ascent - glyph.top;

    full_col, full_row: s32 = -1, -1;
    mid_col, mid_row: s32 = -1, -1;
    clear_col, clear_row: s32 = -1, -1;

    for row: 0..glyph.h - 1 {
        for col: 0..glyph.w - 1 {
            coverage := smoke_glyph_coverage(font, glyph, col, row);
            if coverage == 255 && full_col < 0 {
                full_col = col;
                full_row = row;
            } else if coverage > 0 && coverage < 255 && mid_col < 0 && col + 1 < glyph.w {
                mid_col = col;
                mid_row = row;
            } else if coverage == 0 && clear_col < 0 {
                clear_col = col;
                clear_row = row;
            }
        }
    }

    smoke_check(checks, failures, full_col >= 0 && mid_col >= 0 && clear_col >= 0,
                "'R' bitmap has no full/intermediate/clear texels (% / % / %)", full_col, mid_col, clear_col);
    if full_col < 0 || mid_col < 0 || clear_col < 0 return;

    width: s32 = 160;
    height: s32 = 96;
    open := smoke_glyph_frame(instance, device, root, renderer, Mu.Rect.{ 0, 0, width, height }, width, height);
    if open.count != width * height * 4 {
        smoke_check(checks, failures, false, "unclipped glyph frame has % bytes", open.count);
        array_free(open);
        return;
    }

    smoke_glyph_expect(checks, failures, open, width, "full", gx + full_col, gy + full_row, 255);
    smoke_glyph_expect(checks, failures, open, width, "intermediate", gx + mid_col, gy + mid_row,
                       smoke_glyph_coverage(font, glyph, mid_col, mid_row));
    smoke_glyph_expect(checks, failures, open, width, "clear", gx + clear_col, gy + clear_row, 0);

    clip_x := gx + mid_col + 1;
    clipped := smoke_glyph_frame(instance, device, root, renderer, Mu.Rect.{ 0, 0, clip_x, height }, width, height);
    if clipped.count != width * height * 4 {
        smoke_check(checks, failures, false, "clipped glyph frame has % bytes", clipped.count);
        array_free(open);
        array_free(clipped);
        return;
    }

    source := smoke_pixel(open, width, gx + mid_col, gy + mid_row);
    surviving := smoke_pixel(clipped, width, gx + mid_col, gy + mid_row);
    smoke_check(checks, failures, smoke_channels_near(source, surviving, 1),
                "clipped glyph pixel (%, %, %) differs from its unclipped source (%, %, %)",
                surviving[0], surviving[1], surviving[2], source[0], source[1], source[2]);

    outside := smoke_pixel(clipped, width, clip_x, gy + mid_row);
    smoke_check(checks, failures, smoke_color_ok(outside, 0.0, 0.0, 0.0),
                "glyph pixel past the clip is (%, %, %), expected the opaque black clear",
                outside[0], outside[1], outside[2]);

    array_free(open);
    array_free(clipped);
}

smoke_glyph_coverage :: (font: mui.Font, glyph: mui.Glyph, col, row: s32) -> s32 {
    index := (cast(s64) (glyph.y + row) * mui.ATLAS_SIZE + cast(s64) (glyph.x + col)) * 4 + 3;
    return cast(s32) font.pixels[index];
}

// Draws GLYPH_FIXTURE_TEXT in white over an opaque black clear with the given
// viewport clip and returns the RGBA8 readback (empty on failure).
smoke_glyph_frame :: (instance: WGPUInstance, device: WGPUDevice, root: *tgpu.Root,
                      renderer: *mui.Renderer, clip: Mu.Rect, width, height: s32) -> [] u8 {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    texture, texture_ok := smoke_texture(device, width, height);
    if !texture_ok return .[];
    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);
    if !view return .[];
    defer wgpuTextureViewRelease(view);

    prior := context.mu_ctx;
    context.mu_ctx = renderer.ctx;
    defer context.mu_ctx = prior;

    Mu.begin();
    // MicroUI exposes push_clip_rect only for a non-empty stack, so a bare
    // fixture seeds the base clip directly (the rect a root container pushes).
    clip_stack := *context.mu_ctx.clip_stack;
    clip_stack.items[clip_stack.idx] = clip;
    clip_stack.idx += 1;
    Mu.draw_text(cast(Mu.Font) *renderer.font, GLYPH_FIXTURE_TEXT, GLYPH_FIXTURE_POS,
                 Mu.Color.{ 255, 255, 255, 255 });
    clip_stack.idx -= 1;
    Mu.end();

    attachment: tgpu.Color_Attachment;
    attachment.view = view;
    attachment.clear_value = GLYPH_FIXTURE_CLEAR;

    wgpuDevicePushErrorScope(device, .Validation);
    draw, count, frame_ok := mui.frame(renderer, width, height, attachment);
    outcome: tgpu.Draw_Outcome = .Failed;
    if frame_ok outcome = tgpu.drawMany(.[tgpu.frameDraw(draw, count)]);
    error_type, message := webgpu_pop_error_scope(instance, device);
    if outcome != .Drawn || error_type != .NoError {
        log_error("ui-example smoke: glyph frame gave % / % %", outcome, error_type, message);
        return .[];
    }

    return webgpu_read_texture(instance, device, root.queue, texture, width, height);
}

// Full tint alpha and an opaque black clear leave the source coverage in every
// RGB channel of the blended pixel.
smoke_glyph_expect :: (checks: *s64, failures: *s64, pixels: [] u8, width: s32, label: string,
                       x, y: s32, coverage: s32) {
    pixel := smoke_pixel(pixels, width, x, y);
    smoke_check(checks, failures,
                smoke_near(pixel[0], coverage, 2) && smoke_near(pixel[1], coverage, 2) &&
                smoke_near(pixel[2], coverage, 2) && pixel[3] >= 254,
                "% glyph texel at (%, %) is (%, %, %, %), expected coverage %",
                label, x, y, pixel[0], pixel[1], pixel[2], pixel[3], coverage);
}

// Sentinel text callbacks prove the failed creation restored the prior ones.
smoke_prior_width :: (font: Mu.Font, str: string) -> int {
    return -7;
}

smoke_prior_height :: (font: Mu.Font) -> int {
    return -9;
}

// A different context is active throughout: creating the example UI, evaluating
// it, delivering input and releasing it must each restore that context.
smoke_check_ui_lifecycle :: (checks: *s64, failures: *s64, root: *tgpu.Root,
                             format: WGPUTextureFormat) {
    other := New(Mu.Context);
    if !other {
        smoke_check(checks, failures, false, "could not allocate the lifecycle sentinel context");
        return;
    }
    defer free(other);

    prior := context.mu_ctx;
    context.mu_ctx = other;
    defer context.mu_ctx = prior;

    probe: Ui_State;
    created := ui_new(*probe, root, format);
    smoke_check(checks, failures, created, "the lifecycle probe UI could not be created");
    if !created return;
    smoke_check(checks, failures, context.mu_ctx == other, "ui_new replaced the active MicroUI context");

    ui_evaluate(*probe);
    smoke_check(checks, failures, context.mu_ctx == other, "ui_evaluate replaced the active MicroUI context");

    smoke_check(checks, failures, probe.rects_valid && probe.green_rect.w > 0,
                "the lifecycle probe UI has no button rects");
    if probe.rects_valid {
        x := probe.green_rect.x + probe.green_rect.w / 2;
        y := probe.green_rect.y + probe.green_rect.h / 2;
        smoke_apply(*probe, .[
            smoke_pointer(.DOWN, x, y),
            smoke_pointer(.UP, x, y),
        ]);
        smoke_check(checks, failures, context.mu_ctx == other, "ui_apply_events replaced the active MicroUI context");
        smoke_check(checks, failures, probe.choice == .Green, "the lifecycle probe press did not select Green");
    }

    ui_release(*probe);
    smoke_check(checks, failures, context.mu_ctx == other, "ui_release replaced the active MicroUI context");
}

// Frame assembly: an overlay that produced no vertices submits only the circle
// pass, and the populated path still loads the circle's result underneath.
smoke_check_empty_overlay :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                              root: *tgpu.Root, scene: *Ui_Example_Scene) {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    prior := context.mu_ctx;
    context.mu_ctx = scene.ui.ctx;
    Mu.begin();
    Mu.end();
    context.mu_ctx = prior;

    texture, texture_ok := smoke_texture(device, 640, 480);
    smoke_check(checks, failures, texture_ok, "could not create the empty-overlay texture");
    if !texture_ok return;
    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);
    if !view {
        smoke_check(checks, failures, false, "could not create the empty-overlay view");
        return;
    }
    defer wgpuTextureViewRelease(view);

    circle_attachment: tgpu.Color_Attachment;
    circle_attachment.view = view;
    circle_attachment.clear_value = UI_CLEAR;
    ui_attachment := circle_attachment;
    ui_attachment.load_op = .Load;

    circle_target := tgpu.withColorAttachment(scene.circle_state, circle_attachment);
    smoke_check(checks, failures, circle_target.state.pipeline.pipeline != null,
                "could not prepare the circle-only target");
    if !circle_target.state.pipeline.pipeline return;

    ui_draw, ui_count, ui_ok := mui.frame(scene.ui.renderer, 640, 480, ui_attachment);
    smoke_check(checks, failures, ui_ok && ui_count == 0,
                "empty command list produced % vertices (ok %)", ui_count, ui_ok);
    if !ui_ok return;

    draws: [2] tgpu.Frame_Draw;
    draws[0] = tgpu.frameDraw(circle_target, 3);
    count: s64 = 1;
    if ui_count > 0 {
        draws[count] = tgpu.frameDraw(ui_draw, ui_count);
        count += 1;
    }

    wgpuDevicePushErrorScope(device, .Validation);
    outcome := tgpu.drawMany(array_view(draws, 0, count));
    error_type, message := webgpu_pop_error_scope(instance, device);
    smoke_check(checks, failures, outcome == .Drawn && error_type == .NoError,
                "circle-only frame gave % / % %", outcome, error_type, message);
    if outcome != .Drawn return;

    pixels := webgpu_read_texture(instance, device, root.queue, texture, 640, 480);
    smoke_expect_frame(checks, failures, pixels, 640, 480, 1.0, 0.0, 0.0, "circle-only overlay frame");
    if pixels.count == 640 * 480 * 4 && scene.ui.rects_valid {
        inside := smoke_pixel(pixels, 640, scene.ui.red_rect.x + 4, scene.ui.red_rect.y + 4);
        smoke_check(checks, failures, smoke_color_ok(inside, 0.05, 0.05, 0.08),
                    "empty overlay left UI pixels at (%, %): (%, %, %)",
                    scene.ui.red_rect.x + 4, scene.ui.red_rect.y + 4, inside[0], inside[1], inside[2]);
    }
    array_free(pixels);
}

smoke_bytes_equal :: (a, b: [] u8) -> bool {
    if a.count != b.count return false;
    for byte: a if byte != b[it_index] return false;
    return true;
}

smoke_channels_near :: (a, b: [4] s32, tolerance: s32) -> bool {
    for channel: a if !smoke_near(channel, b[it_index], tolerance) return false;
    return true;
}

ICON_FIXTURE_SIZE :: 24;
ICON_FIXTURE_STEP :: 40;
ICON_FIXTURE_Y :: 20;
ICON_FIXTURE_CLEAR :: WGPUColor.{ 0.0, 0.0, 0.0, 1.0 };

// Icon conversion: each MicroUI icon paints a visible shape (not a solid
// block), and a clip boundary through the close icon matches the unclipped
// draw on the surviving side and clears the texels past it.
smoke_check_icons :: (checks: *s64, failures: *s64, instance: WGPUInstance, device: WGPUDevice,
                      root: *tgpu.Root) {
    ctx, style, pair_ok := smoke_ui_context();
    smoke_check(checks, failures, pair_ok, "could not allocate the icon fixture context/style");
    if !pair_ok return;
    defer smoke_free_ui_context(ctx, style);

    renderer, created := mui.create_renderer(root, ctx, SMOKE_FORMAT);
    smoke_check(checks, failures, created, "icon fixture renderer creation failed");
    if !created return;
    defer mui.release_renderer(renderer);

    width: s32 = 200;
    height: s32 = 64;
    open := smoke_icon_frame(instance, device, root, renderer, Mu.Rect.{ 0, 0, width, height }, width, height);
    if open.count != width * height * 4 {
        smoke_check(checks, failures, false, "icon fixture frame has % bytes", open.count);
        array_free(open);
        return;
    }

    size: s32 = ICON_FIXTURE_SIZE;
    close_x: s32 = 20;
    close_y: s32 = ICON_FIXTURE_Y;
    center := smoke_pixel(open, width, close_x + size / 2, close_y + size / 2);
    smoke_check(checks, failures, center[0] > 200 && center[1] > 200 && center[2] > 200,
                "close icon center is (%, %, %), expected its white bars", center[0], center[1], center[2]);

    corner := smoke_pixel(open, width, close_x + 2, close_y + 2);
    smoke_check(checks, failures, corner[0] < 20 && corner[1] < 20 && corner[2] < 20,
                "close icon corner is (%, %, %), expected the clear colour", corner[0], corner[1], corner[2]);

    for icon: 1..3 {
        icon_x := close_x + cast(s32) icon * ICON_FIXTURE_STEP;
        found := false;
        for y: 0..size - 1 {
            for x: 0..size - 1 {
                pixel := smoke_pixel(open, width, icon_x + x, close_y + y);
                if pixel[0] > 150 && pixel[1] > 150 && pixel[2] > 150 found = true;
            }
        }
        smoke_check(checks, failures, found, "icon % has no visible pixels", icon + 1);
    }

    clip_x := close_x + size / 2;
    clipped := smoke_icon_frame(instance, device, root, renderer, Mu.Rect.{ 0, 0, clip_x, height }, width, height);
    if clipped.count != width * height * 4 {
        smoke_check(checks, failures, false, "clipped icon frame has % bytes", clipped.count);
        array_free(open);
        array_free(clipped);
        return;
    }

    source := smoke_pixel(open, width, close_x + 10, close_y + 10);
    surviving := smoke_pixel(clipped, width, close_x + 10, close_y + 10);
    smoke_check(checks, failures, smoke_channels_near(source, surviving, 1),
                "clipped icon pixel (%, %, %) differs from its unclipped source (%, %, %)",
                surviving[0], surviving[1], surviving[2], source[0], source[1], source[2]);

    outside := smoke_pixel(clipped, width, clip_x + 2, close_y + size / 2);
    smoke_check(checks, failures, smoke_color_ok(outside, 0.0, 0.0, 0.0),
                "icon pixel past the clip is (%, %, %), expected the clear colour",
                outside[0], outside[1], outside[2]);

    array_free(open);
    array_free(clipped);
}

// Draws the four MicroUI icons in white over an opaque black clear with the
// given clip and returns the RGBA8 readback (empty on failure).
smoke_icon_frame :: (instance: WGPUInstance, device: WGPUDevice, root: *tgpu.Root,
                     renderer: *mui.Renderer, clip: Mu.Rect, width, height: s32) -> [] u8 {
    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    texture, texture_ok := smoke_texture(device, width, height);
    if !texture_ok return .[];
    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);
    if !view return .[];
    defer wgpuTextureViewRelease(view);

    prior := context.mu_ctx;
    context.mu_ctx = renderer.ctx;
    defer context.mu_ctx = prior;

    icons := Mu.Icon.[.CLOSE, .CHECK, .COLLAPSED, .EXPANDED];

    Mu.begin();
    // MicroUI exposes push_clip_rect only for a non-empty stack, so a bare
    // fixture seeds the base clip directly (the rect a root container pushes).
    clip_stack := *context.mu_ctx.clip_stack;
    clip_stack.items[clip_stack.idx] = clip;
    clip_stack.idx += 1;
    for icon, index: icons {
        rect := Mu.Rect.{ 20 + cast(s32) index * ICON_FIXTURE_STEP, ICON_FIXTURE_Y,
                           ICON_FIXTURE_SIZE, ICON_FIXTURE_SIZE };
        Mu.draw_icon(icon, rect, Mu.Color.{ 255, 255, 255, 255 });
    }
    clip_stack.idx -= 1;
    Mu.end();

    attachment: tgpu.Color_Attachment;
    attachment.view = view;
    attachment.clear_value = ICON_FIXTURE_CLEAR;

    wgpuDevicePushErrorScope(device, .Validation);
    draw, count, frame_ok := mui.frame(renderer, width, height, attachment);
    outcome: tgpu.Draw_Outcome = .Failed;
    if frame_ok outcome = tgpu.drawMany(.[tgpu.frameDraw(draw, count)]);
    error_type, message := webgpu_pop_error_scope(instance, device);
    if outcome != .Drawn || error_type != .NoError {
        log_error("ui-example smoke: icon frame gave % / % %", outcome, error_type, message);
        return .[];
    }

    return webgpu_read_texture(instance, device, root.queue, texture, width, height);
}

// Title-bar dragging and the close control on a fresh UI: the window follows
// the pointer delta, the close box hides it, and reopening restores it.
smoke_check_window_controls :: (checks: *s64, failures: *s64, root: *tgpu.Root,
                                format: WGPUTextureFormat) {
    probe: Ui_State;
    if !ui_new(*probe, root, format) {
        smoke_check(checks, failures, false, "could not create the window-controls UI");
        return;
    }
    defer ui_release(*probe);

    ui_evaluate(*probe);
    smoke_check(checks, failures, probe.rects_valid && probe.window_rect.w > 0,
                "window-controls UI has no window rect");
    if !probe.rects_valid || probe.window_rect.w <= 0 return;

    title_height := probe.style.title_height;
    title_x := probe.window_rect.x + 20;
    title_y := probe.window_rect.y + title_height / 2;

    // Sync the pointer first so the press starts a zero-length drag.
    smoke_apply(*probe, .[smoke_pointer(.MOVE, title_x, title_y)]);
    ui_evaluate(*probe);

    before := probe.window_rect;
    smoke_apply(*probe, .[smoke_pointer(.DOWN, title_x, title_y)]);
    ui_evaluate(*probe);

    smoke_apply(*probe, .[smoke_pointer(.MOVE, title_x + 30, title_y + 20)]);
    ui_evaluate(*probe);
    moved := probe.window_rect;
    smoke_check(checks, failures, moved.x == before.x + 30 && moved.y == before.y + 20,
                "title drag moved the window by (%, %), expected (30, 20)",
                moved.x - before.x, moved.y - before.y);

    smoke_apply(*probe, .[smoke_pointer(.UP, title_x + 30, title_y + 20)]);
    ui_evaluate(*probe);

    // The close control is the title bar's top-right square.
    close_x := probe.window_rect.x + probe.window_rect.w - title_height / 2;
    close_y := probe.window_rect.y + title_height / 2;
    smoke_apply(*probe, .[smoke_pointer(.MOVE, close_x, close_y)]);
    ui_evaluate(*probe);
    smoke_apply(*probe, .[
        smoke_pointer(.DOWN, close_x, close_y),
        smoke_pointer(.UP, close_x, close_y),
    ]);
    ui_evaluate(*probe);
    smoke_check(checks, failures, !probe.rects_valid, "close control left the window open");

    ui_reopen(*probe);
    ui_evaluate(*probe);
    smoke_check(checks, failures, probe.rects_valid, "reopen did not bring the window back");
}
