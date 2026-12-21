// OGPU text scene for ogpu-msdftext: the styled mesh, material uniforms and
// nine reveal presets, plus the demo client that owns the renderer, camera,
// font, text and GUI pane. Follows the upstream MSDFTextExample wiring:
// perspective camera at (0,0,7), white clear, black fill, orange outline.

#import "Basic";
#import "Extensions/Assets";
#import "Extensions/WebGPU";

MSDF_SHADER_PATH :: "assets/ogpu/msdftext/text.wgsl";
TEXT_SIZE :: 1.0;
TEXT_WRAP :: 4.0;
TEXT_LINE_HEIGHT :: 1.1;
TEXT_LETTER_SPACING :: -0.05;
TEXT_UNIFORM_BYTES :: 176;
TEXT_SCENE_BACKGROUND :: WGPUColor.{ 1, 1, 1, 1 };

// The text.wgsl Uniforms block, field for field. Host layout must reproduce
// the WGSL offsets exactly (scalars packed after vec3f members, u32
// selectors at the tail); text_uniform_layout_ok verifies at startup.
Text_Uniforms :: struct {
    uColor: [4] float32;
    uOutlineColor: [4] float32;
    uOffset: [3] float32;
    uOutline: float32;
    uRotation: [3] float32;
    uOpacity: float32;
    uScale: [3] float32;
    uBlur: float32;
    uCounts: [3] float32;
    uTimeline: float32;
    uOffsetPercent: [2] float32;
    uOrigin: [2] float32;
    uWipe: [2] float32;
    uWipeSoftness: float32;
    uDuration: float32;
    uStagger: float32;
    uPxRange: float32;
    uEmPx: float32;
    uStaggerBy: u32;
    uMaskBy: u32;
    uOrder: u32;
    uEase: u32;
    uSeed: u32;
    uEm: float32;
    uWireframe: float32;
}

Text_Preset :: struct {
    name: string;
    split: u32;
    mask: u32;
    order: u32;
    ease: u32;
    duration: float;
    stagger: float;
    origin: [2] float;
    wipe: [2] float;
    wipe_softness: float;
    from_offset: [3] float;
    from_offset_percent: [2] float;
    from_rotation: [3] float;
    from_scale: [3] float;
    from_opacity: float;
    from_blur: float;
}

TEXT_PRESETS: [9] Text_Preset = .[
    .{ name = "lines-slide", split = TEXT_SPLIT_LINES, mask = TEXT_MASK_LINES,
       order = TEXT_ORDER_START, ease = 5, duration = 1.1, stagger = 0.12,
       origin = .[0.5, 0.5], wipe = .[0, 0], wipe_softness = 0.1,
       from_offset_percent = .[0, -100], from_scale = .[1, 1, 1], from_opacity = 1 },
    .{ name = "chars-slide", split = TEXT_SPLIT_CHARS, mask = TEXT_MASK_LINES,
       order = TEXT_ORDER_START, ease = 4, duration = 0.9, stagger = 0.02,
       origin = .[0.5, 0.5], wipe = .[0, 0], wipe_softness = 0.1,
       from_offset_percent = .[0, -100], from_scale = .[1, 1, 1], from_opacity = 1 },
    .{ name = "words-slide", split = TEXT_SPLIT_WORDS, mask = TEXT_MASK_WORDS,
       order = TEXT_ORDER_START, ease = 3, duration = 1.0, stagger = 0.06,
       origin = .[0, 0], wipe = .[0, 0], wipe_softness = 0.1,
       from_offset_percent = .[0, -100], from_rotation = .[0, 0, 6],
       from_scale = .[1, 1, 1], from_opacity = 1 },
    .{ name = "lines-wipe", split = TEXT_SPLIT_LINES, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_START, ease = 9, duration = 1.2, stagger = 0.1,
       origin = .[0.5, 0.5], wipe = .[1, 0], wipe_softness = 0.15,
       from_offset = .[-0.2, 0, 0], from_scale = .[1, 1, 1], from_opacity = 0.4 },
    .{ name = "chars-wipe", split = TEXT_SPLIT_CHARS, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_START, ease = 2, duration = 0.6, stagger = 0.025,
       origin = .[0.5, 0.5], wipe = .[0, 1], wipe_softness = 0.3,
       from_scale = .[1, 1, 1], from_opacity = 1 },
    .{ name = "chars-fade-up", split = TEXT_SPLIT_CHARS, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_START, ease = 3, duration = 0.8, stagger = 0.025,
       origin = .[0.5, 0.5], wipe = .[0, 0], wipe_softness = 0.1,
       from_offset = .[0, -0.4, 0], from_scale = .[1, 1, 1], from_opacity = 0 },
    .{ name = "chars-blur", split = TEXT_SPLIT_CHARS, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_RANDOM, ease = 2, duration = 1.0, stagger = 0.03,
       origin = .[0.5, 0.5], wipe = .[0, 0], wipe_softness = 0.1,
       from_scale = .[1.25, 1.25, 1.25], from_opacity = 0, from_blur = 0.12 },
    .{ name = "words-flip", split = TEXT_SPLIT_WORDS, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_START, ease = 6, duration = 1.1, stagger = 0.08,
       origin = .[0.5, 0], wipe = .[0, 0], wipe_softness = 0.1,
       from_offset = .[0, 0, -0.3], from_rotation = .[-90, 0, 0],
       from_scale = .[1, 1, 1], from_opacity = 0 },
    .{ name = "chars-pop", split = TEXT_SPLIT_CHARS, mask = TEXT_MASK_NONE,
       order = TEXT_ORDER_CENTER, ease = 6, duration = 0.7, stagger = 0.03,
       origin = .[0.5, 0.5], wipe = .[0, 0], wipe_softness = 0.1,
       from_rotation = .[0, 0, -25], from_scale = .[0, 0, 0], from_opacity = 0 },
];

// Group(0) resources by WGSL variable name: uniforms, atlasSampler, tMap.
Msdf_Text_Resources :: struct {
    uniforms: ogpu.Uniform_Buffer;
    atlasSampler: ogpu.Sampler;
    tMap: ogpu.Texture_View;
}

Msdf_Text :: struct {
    mesh: *ogpu.Mesh;
    geometry: ogpu.Geometry;
    uniforms: ogpu.Uniform_Buffer;
    group: ogpu.Bind_Group;
    values: Text_Uniforms;
    uploaded: [TEXT_UNIFORM_BYTES] u8;
    uniform_uploads: u64;
    source: string;
    geometry_builds: u64;
    layout: Text_Layout;
    glyph_count: s64;
    counts: [3] s32;
    time: float;
    total_duration: float;
    direction: s32;
    just_started: bool;
    reveal_split: u32;
    reveal_order: u32;
    reveal_duration: float;
    reveal_stagger: float;
}

Msdf_Demo :: struct {
    renderer: ogpu.Renderer;
    camera: ogpu.Camera;
    orbit: ogpu.Orbit;
    scene: ogpu.Transform;
    shader: ogpu.Shader;
    font: Msdf_Font;
    text: Msdf_Text;
    gui: Msdf_Gui;
    width: s32;
    height: s32;
    resize_width: s32;
    resize_height: s32;
    suspended := true;
    overlay_passes: u64;
}

// Caller owns stable storage and calls msdf_demo_deinit even on failure.
msdf_demo_init :: (demo: *Msdf_Demo, options: ogpu.Renderer_Options, width, height: s32,
                   shader_path := MSDF_SHADER_PATH,
                   json_path := MSDF_ATLAS_JSON, png_path := MSDF_ATLAS_PNG) -> bool {
    demo.* = .{};
    if !ogpu.init_renderer(*demo.renderer, options) return false;
    ogpu.renderer_set_clear_color(*demo.renderer, TEXT_SCENE_BACKGROUND);

    aspect: float = 1.0;
    if width > 0 && height > 0 aspect = cast(float) width / cast(float) height;
    ogpu.init_camera(*demo.camera, .{ aspect = aspect, fov_degrees = 45 });
    ogpu.set_position(*demo.camera.transform, .{ 0, 0, 7 });
    ogpu.look_at(*demo.camera, .{});
    ogpu.init_orbit(*demo.orbit, *demo.camera);
    ogpu.init_transform(*demo.scene);

    if !text_uniform_layout_ok() return false;

    if !msdf_font_load(*demo.font, *demo.renderer.gpu, json_path, png_path) return false;

    bytes, loaded := load_asset(shader_path);
    defer array_free(bytes);
    if !loaded || bytes.count == 0 {
        log_error("OGPU MSDFText: missing or empty shader '%'", shader_path);
        return false;
    }
    if !ogpu.init_shader(*demo.shader, *demo.renderer.gpu, .{
        label = "msdf-text-shader", code = cast(string) bytes,
        layouts = *demo.renderer.engine_layouts, cache = *demo.renderer.layout_cache,
    }) return false;

    text := *demo.text;
    uniforms_ok: bool;
    text.uniforms, uniforms_ok = ogpu.create_uniform_buffer(*demo.renderer.gpu, TEXT_UNIFORM_BYTES);
    if !uniforms_ok return false;
    text.values.uColor = .[0, 0, 0, 1];
    text.values.uOutlineColor = .[0.9, 0.42, 0.22, 1];
    text.values.uPxRange = demo.font.px_range;
    text.values.uEmPx = demo.font.em_px;
    text.values.uEm = TEXT_SIZE;
    text.values.uScale = .[1, 1, 1];
    text.values.uOpacity = 1;

    gui_ok := msdf_gui_init(*demo.gui, options.device, ogpu.renderer_format(*demo.renderer));
    if !gui_ok return false;

    if !text_set_text(demo, "don't panic") return false;

    group_ok: bool;
    text.group, group_ok = ogpu.create_bind_group(*demo.shader, 0, Msdf_Text_Resources.{
        uniforms = text.uniforms,
        atlasSampler = demo.font.sampler,
        tMap = demo.font.texture.view,
    });
    if !group_ok return false;

    mesh_ok: bool;
    text.mesh, mesh_ok = ogpu.create_mesh(.{
        label = "msdf-text",
        geometry = *text.geometry,
        shader = *demo.shader,
        state = .{ transparent = true, depth_write = false, depth_test = true, cull_mode = .None },
        frustum_culled = false,
    });
    if !mesh_ok return false;
    text.mesh.bind_groups[0] = text.group;
    if !ogpu.set_parent(*text.mesh.transform, *demo.scene) return false;

    demo_replay(demo);
    return msdf_demo_resize(demo, width, height);
}

msdf_demo_deinit :: (demo: *Msdf_Demo) {
    ogpu.destroy_mesh(demo.text.mesh);
    ogpu.destroy_bind_group(*demo.text.group);
    ogpu.destroy_uniform_buffer(*demo.text.uniforms);
    ogpu.destroy_geometry(*demo.text.geometry);
    text_layout_free(*demo.text.layout);
    free(demo.text.source.data);
    msdf_gui_free(*demo.gui);
    msdf_font_free(*demo.font);
    ogpu.deinit_transform(*demo.scene);
    ogpu.deinit_camera(*demo.camera);
    // Drop cached pipelines before the shader and layouts they were built from.
    ogpu.clear_pipeline_registry(*demo.renderer.pipelines);
    ogpu.destroy_shader(*demo.shader);
    ogpu.destroy_renderer(*demo.renderer);
    demo.* = .{};
}

// One drawn frame: GUI evaluation, playback advance, uniform upload, then
// the scene render with the GUI overlay encoded by the post-render callback
// into the same submission. Only drawn frames consume playback/orbit steps.
msdf_demo_update :: (demo: *Msdf_Demo, delta: float,
                     target: *ogpu.Offscreen_Target = null) -> ogpu.Render_Status {
    if demo.suspended return .SUSPENDED;

    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    previous: Text_Playhead;
    submits := demo.renderer.submits;
    overlays := demo.overlay_passes;
    msdf_gui_evaluate(demo, *previous, delta);
    defer {
        if submits == demo.renderer.submits {
            text_seek(*demo.text, previous.time);
            demo.text.direction = previous.direction;
            demo.text.just_started = previous.just_started;
            demo.overlay_passes = overlays;
        }
    }
    if !text_flush_uniforms(demo) return .FAILED;

    status: ogpu.Render_Status;
    if target {
        status = ogpu.renderer_render_scene(*demo.renderer, *demo.scene, *demo.camera, target,
                                            post_render = msdf_gui_post_render,
                                            userdata = cast(*void) demo);
    } else {
        status = ogpu.renderer_frame(*demo.renderer, *demo.scene, *demo.camera,
                                     post_render = msdf_gui_post_render,
                                     userdata = cast(*void) demo);
    }

    if status != .DRAWN return status;
    if demo.renderer.pipelines.failures != 0 return .FAILED;
    ogpu.update_orbit(*demo.orbit);
    return .DRAWN;
}

msdf_demo_resize :: (demo: *Msdf_Demo, width, height: s32) -> bool {
    if width == demo.resize_width && height == demo.resize_height && !demo.suspended return true;
    demo.resize_width = width;
    demo.resize_height = height;
    demo.width = width;
    demo.height = height;
    demo.suspended = width <= 0 || height <= 0;
    if demo.suspended return true;
    demo.camera.aspect = cast(float) width / cast(float) height;
    ogpu.update_projection_matrix(*demo.camera);
    return ogpu.renderer_resize(*demo.renderer, width, height);
}

// Rebuilds the text geometry from a new layout, keeping the last valid
// geometry live on failure. The mesh, material and atlas are reused.
text_set_text :: (demo: *Msdf_Demo, text: string) -> bool {
    if demo.text.geometry_builds != 0 && demo.text.source == text return true;
    layout := layout_text(*demo.font, text, TEXT_SIZE, TEXT_WRAP, TEXT_LINE_HEIGHT, TEXT_LETTER_SPACING);

    candidate, built := text_build_geometry(demo, *layout);
    if !built {
        text_layout_free(*layout);
        log_error("OGPU MSDFText: could not build the text geometry for '%'", text);
        return false;
    }

    progress := text_progress(*demo.text);
    had_layout := demo.text.mesh != null;
    source := copy_string(text);

    ogpu.destroy_geometry(*demo.text.geometry);
    demo.text.geometry = candidate;
    free(demo.text.source.data);
    demo.text.source = source;
    demo.text.geometry_builds += 1;
    if had_layout demo.text.mesh.geometry = *demo.text.geometry;
    text_layout_free(*demo.text.layout);
    demo.text.layout = layout;
    demo.text.glyph_count = layout.glyphs.count;
    demo.text.counts = layout.counts;
    demo.text.values.uCounts = .[cast(float32) layout.counts[0],
                                 cast(float32) layout.counts[1],
                                 cast(float32) layout.counts[2]];
    demo.text.total_duration = text_span(*demo.text);
    if had_layout text_seek(*demo.text, progress * demo.text.total_duration);
    if demo.text.mesh demo.text.mesh.manual_render = layout.glyphs.count == 0;
    return true;
}

text_flush_uniforms :: (demo: *Msdf_Demo) -> bool {
    text := *demo.text;
    source := cast(*u8) *text.values;
    if text.uniform_uploads != 0 && memcmp(text.uploaded.data, source, size_of(Text_Uniforms)) == 0 return true;

    backing: [TEXT_UNIFORM_BYTES] u8;
    memcpy(backing.data, source, size_of(Text_Uniforms));
    if !ogpu.write_uniform_buffer(*demo.renderer.gpu, *text.uniforms, backing) return false;
    text.uploaded = backing;
    text.uniform_uploads += 1;
    return true;
}

#scope_module

// The host struct must land every member at its WGSL offset; the block is
// 168 bytes of members in a 176-byte WGSL stride (16-byte struct alignment).
text_uniform_layout_ok :: () -> bool {
    expected: [25] s64 = .[0, 16, 32, 44, 48, 60, 64, 76, 80, 92, 96, 104, 112, 120, 124, 128,
                          132, 136, 140, 144, 148, 152, 156, 160, 164];
    info := type_info(Text_Uniforms);
    if info.members.count != 25 || size_of(Text_Uniforms) != 168 {
        log_error("OGPU MSDFText: Text_Uniforms has % members / % bytes, expected 25 / 168",
                  info.members.count, size_of(Text_Uniforms));
        return false;
    }
    for member, index: info.members {
        if member.offset_in_bytes != expected[index] {
            log_error("OGPU MSDFText: Text_Uniforms.% offset % != WGSL %",
                      member.name, member.offset_in_bytes, expected[index]);
            return false;
        }
    }
    return true;
}

text_build_geometry :: (demo: *Msdf_Demo, layout: *Text_Layout) -> geometry: ogpu.Geometry, success: bool {
    glyphs := layout.glyphs;
    count := max(glyphs.count, 1);
    rects: [..] float32;
    atlases: [..] float32;
    ids: [..] float32;
    char_boxes: [..] float32;
    word_boxes: [..] float32;
    line_boxes: [..] float32;
    defer array_free(rects);
    defer array_free(atlases);
    defer array_free(ids);
    defer array_free(char_boxes);
    defer array_free(word_boxes);
    defer array_free(line_boxes);

    array_resize(*rects, count * 4);
    array_resize(*atlases, count * 4);
    array_resize(*ids, count * 4);
    array_resize(*char_boxes, count * 4);
    array_resize(*word_boxes, count * 4);
    array_resize(*line_boxes, count * 4);

    for glyph, index: glyphs {
        base := index * 4;
        for component: 0..3 {
            rects[base + component] = cast(float32) glyph.rect[component];
            atlases[base + component] = cast(float32) glyph.uv[component];
            char_boxes[base + component] = cast(float32) glyph.char_box[component];
            word_boxes[base + component] = cast(float32) glyph.word_box[component];
            line_boxes[base + component] = cast(float32) glyph.line_box[component];
        }
        ids[base] = cast(float32) glyph.char_id;
        ids[base + 1] = cast(float32) glyph.word_id;
        ids[base + 2] = cast(float32) glyph.line_id;
    }

    quad: [8] float32 = .[0, 0, 1, 0, 0, 1, 1, 1];
    indices: [6] u16 = .[0, 1, 2, 2, 1, 3];

    return ogpu.create_geometry(*demo.renderer.gpu, .[
        .{ location = 0, format = .Float32x2, components = 2, data = text_float_bytes(quad) },
        .{ location = 1, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(rects) },
        .{ location = 2, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(atlases) },
        .{ location = 3, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(ids) },
        .{ location = 4, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(char_boxes) },
        .{ location = 5, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(word_boxes) },
        .{ location = 6, format = .Float32x4, components = 4, step_mode = .Instance, data = text_float_bytes(line_boxes) },
    ], indices);
}

text_float_bytes :: (values: [] float32) -> [] u8 {
    bytes: [] u8;
    bytes.data = cast(*u8) values.data;
    bytes.count = values.count * size_of(float32);
    return bytes;
}
