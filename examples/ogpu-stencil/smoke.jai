// Offscreen ogpu-stencil checks. Build with:
//   jaic -import_dir modules examples/ogpu-stencil/smoke.jai -exe .build/ogpu_stencil_smoke.exe
//
// Order follows the plan gates: a tiny stencil-write/sample fixture first,
// then shared pipeline/reference/layout behavior, geometry counts, the full
// scene at fixed poses, and finally GUI/input/lifecycle behavior.

#import "Basic"()(MEMORY_DEBUGGER = true, VISUALIZE_MEMORY_DEBUGGER = false);
#import "Math";
#import "File";
#import "System";
#import "String";
#import "Extensions/WebGPU";
#import "Extensions/Image";
#load "stencil_scene.jai";
#load "stencil_view.jai";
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
    print("ogpu stencil smoke memory: % allocations, % bytes leaked\n", count, bytes);
    deinit(*report);
    if !ok || count != 0 exit(1);
}

run_smoke :: () -> bool {
    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("ogpu stencil smoke: could not create an instance");
        return false;
    }
    defer wgpuInstanceRelease(instance);

    adapter := webgpu_request_adapter(instance);
    if !adapter {
        log_error("ogpu stencil smoke: no GPU adapter");
        return false;
    }
    defer wgpuAdapterRelease(adapter);

    device := support.request_device(instance, adapter);
    if !device {
        log_error("ogpu stencil smoke: could not create a device");
        return false;
    }
    defer wgpuDeviceRelease(device);

    queue := wgpuDeviceGetQueue(device);
    defer wgpuQueueRelease(queue);

    if !smoke_check_fixture(instance, device, queue) return false;
    if !smoke_check_fallback(instance, device, queue) return false;

    demo: Stencil_Demo;
    defer stencil_demo_deinit(*demo);

    wgpuDevicePushErrorScope(device, .Validation);
    created := stencil_demo_init(*demo, .{ device = device, queue = queue, format = .RGBA8Unorm }, 640, 480);
    error_type, message := webgpu_pop_error_scope(instance, device);
    msdfcheck(error_type == .NoError, "demo creation validation: %: %", error_type, message);
    if !msdfcheck(created, "demo init failed") return false;

    target, target_ok := ogpu.create_offscreen_target(*demo.renderer.gpu, .{ width = 640, height = 480 });
    if !msdfcheck(target_ok, "offscreen target failed") return false;
    defer ogpu.destroy_offscreen_target(*target);

    smoke_check_geometry(*demo);
    smoke_check_layout_identity(*demo);
    smoke_check_scene(*demo, *target, instance, device, queue);
    smoke_check_references(*demo, *target, instance, device, queue);
    smoke_check_gui(*demo, *target, instance, device, queue);
    smoke_check_selector(*demo, *target, instance, device, queue);
    smoke_check_callback_failure(*demo, *target);
    smoke_check_partial_init(device, queue);

    print("ogpu stencil smoke: % checks, % failed\n", checks, failures);
    return failures == 0;
}

msdfcheck :: (ok: bool, message: string, args: ..Any) -> bool {
    checks += 1;
    if ok return true;
    failures += 1;
    print("FAIL: %\n", tprint(message, ..args));
    return false;
}

smoke_pixel :: (pixels: [] u8, width, x, y: s32) -> [4] s32 {
    base := (cast(s64) y * cast(s64) width + cast(s64) x) * 4;
    return .[cast(s32) pixels[base], cast(s32) pixels[base + 1],
              cast(s32) pixels[base + 2], cast(s32) pixels[base + 3]];
}

smoke_palette_near :: (pixel: [4] s32, entry: s32) -> bool {
    palette: [5][3] s32 = .[
        .[15, 15, 15],
        .[242, 140, 77],
        .[64, 179, 191],
        .[153, 102, 230],
        .[128, 204, 89],
    ];
    want := palette[entry];
    return abs(pixel[0] - want[0]) <= 6 && abs(pixel[1] - want[1]) <= 6 && abs(pixel[2] - want[2]) <= 6;
}

smoke_write_preview :: (pixels: [] u8, width, height: s32, name: string) {
    image := Image.{ width = width, height = height, format = .RGBA8, pixels = pixels };
    png := encode_png(image);
    defer free(png.data);
    path := tprint("%1%2", path_strip_filename(get_path_of_running_executable()), name);
    msdfcheck(write_entire_file(path, png.data, png.count), "could not write preview '%'", path);
}

smoke_render :: (demo: *Stencil_Demo, target: *ogpu.Offscreen_Target, instance: WGPUInstance,
                device: WGPUDevice, queue: WGPUQueue, elapsed: float, delta: float) -> [] u8 {
    status := stencil_demo_update(demo, elapsed, delta, target);
    msdfcheck(status == .DRAWN, "demo update status % != DRAWN", cast(s32) status);
    return webgpu_read_texture(instance, device, queue, target.texture, target.width, target.height);
}

// --- gate 1: tiny stencil fixture ---

Smoke_Fixture :: struct {
    pipeline: ogpu.Fullscreen_Pipeline;
    group: ogpu.Bind_Group;
}

smoke_fixture_post :: (encoder: WGPUCommandEncoder, color_view: WGPUTextureView,
                       width, height: s32, userdata: *void) -> bool {
    fixture := cast(*Smoke_Fixture) userdata;
    return ogpu.fullscreen_blit(*fixture.pipeline, encoder, color_view, *fixture.group);
}

smoke_fail_post :: (encoder: WGPUCommandEncoder, color_view: WGPUTextureView,
                    width, height: s32, userdata: *void) -> bool {
    return false;
}

smoke_check_fixture :: (instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) -> bool {
    wgpuDevicePushErrorScope(device, .Validation);

    renderer: ogpu.Renderer;
    if !msdfcheck(ogpu.init_renderer(*renderer, .{
        device = device, queue = queue, format = .RGBA8Unorm, stencil = true,
    }), "fixture renderer init failed") return false;
    defer ogpu.destroy_renderer(*renderer);

    msdfcheck(renderer.depth_format == .Depth24PlusStencil8,
              "fixture depth format is %, expected Depth24PlusStencil8", renderer.depth_format);

    camera: ogpu.Camera;
    ogpu.init_camera(*camera, .{ aspect = 640.0 / 480.0, fov_degrees = 45 });
    ogpu.set_position(*camera.transform, .{ 0, 0, 3 });
    ogpu.look_at(*camera, .{});
    defer ogpu.deinit_camera(*camera);

    scene: ogpu.Transform;
    ogpu.init_transform(*scene);
    defer ogpu.deinit_transform(*scene);

    gpu := *renderer.gpu;
    quad, quad_ok := ogpu.create_quad(gpu, .{ size = 2 });
    msdfcheck(quad_ok, "fixture quad failed");
    if !quad_ok return false;
    defer ogpu.destroy_geometry(*quad);

    bytes, loaded := load_asset(STENCIL_SCENE_SHADER);
    defer array_free(bytes);
    shader: ogpu.Shader;
    shader_ok := msdfcheck(loaded && ogpu.init_shader(*shader, gpu, .{
        label = "stencil-fixture-shader", code = cast(string) bytes,
        layouts = *renderer.engine_layouts, cache = *renderer.layout_cache,
    }), "fixture shader init failed");
    defer ogpu.destroy_shader(*shader);
    if !shader_ok return false;

    uniforms, uniforms_ok := ogpu.create_uniform_buffer(gpu, 16);
    msdfcheck(uniforms_ok, "fixture uniform buffer failed");
    if !uniforms_ok return false;
    defer ogpu.destroy_uniform_buffer(*uniforms);
    payload: [4] float32 = .[1, 1, 1, 1];
    payload_bytes: [] u8;
    payload_bytes.data = cast(*u8) payload.data;
    payload_bytes.count = 16;
    ogpu.write_uniform_buffer(gpu, *uniforms, payload_bytes);

    group, group_ok := ogpu.create_bind_group(*shader, 0, Stencil_Resources.{ uniforms = uniforms });
    if !msdfcheck(group_ok, "fixture scene bind group failed") return false;
    defer ogpu.destroy_bind_group(*group);

    state := ogpu.Mesh_State.{};
    state.write_mask = cast(WGPUColorWriteMask) 0;
    state.depth_write = false;
    state.stencil_front = .{ enabled = true, compare = .Always, pass = .Replace };

    mesh, mesh_ok := ogpu.create_mesh(.{
        label = "stencil-fixture-quad", geometry = *quad, shader = *shader,
        state = state, stencil_ref = 3, frustum_culled = false,
    });
    if !msdfcheck(mesh_ok, "fixture mesh failed") return false;
    defer ogpu.destroy_mesh(mesh);
    mesh.bind_groups[0] = group;
    ogpu.set_parent(*mesh.transform, *scene);

    fixture: Smoke_Fixture;
    view_bytes, view_loaded := load_asset(STENCIL_VIEW_SHADER);
    defer array_free(view_bytes);
    pipeline_ok := msdfcheck(view_loaded && ogpu.create_fullscreen_pipeline(*fixture.pipeline, gpu,
        *renderer.layout_cache, .{
            label = "stencil-view", code = cast(string) view_bytes, color_format = .RGBA8Unorm,
        }), "fixture fullscreen pipeline failed");
    defer ogpu.destroy_fullscreen_pipeline(*fixture.pipeline);
    if !pipeline_ok return false;

    // Reflection: tStencil is a fragment-visible uint texture.
    tex_binding_found := false;
    for binding: fixture.pipeline.reflection.bindings {
        if binding.name == "tStencil" {
            tex_binding_found = true;
            msdfcheck(binding.group == 0 && binding.binding == 0 &&
                      binding.resource_kind == .TEXTURE_2D &&
                      binding.texture_sample_type == .Uint &&
                      binding.visibility == .Fragment,
                      "tStencil reflected as kind % sample % visibility % group % binding %",
                      binding.resource_kind, binding.texture_sample_type, binding.visibility,
                      binding.group, binding.binding);
        }
    }
    msdfcheck(tex_binding_found, "tStencil binding missing from reflection");

    // The depth attachment is created lazily by resize/render; ensure it
    // exists before creating a view of it.
    if !ogpu.renderer_resize(*renderer, 640, 480) {
        msdfcheck(false, "fixture resize failed");
        return false;
    }

    desc: WGPUTextureViewDescriptor;
    desc.aspect = .StencilOnly;
    native_view := wgpuTextureCreateView(renderer.depth_texture, *desc);
    if !msdfcheck(native_view != null, "stencil-only view creation failed") return false;
    defer wgpuTextureViewRelease(native_view);

    // A float sampled view must be rejected for the uint binding.
    tiny, tiny_ok := ogpu.create_texture_rgba8(gpu, 1, 1, .[255, 255, 255, 255], "smoke-tiny", 1);
    msdfcheck(tiny_ok, "tiny float texture failed");
    if tiny_ok {
        _, mismatch_ok := ogpu.fullscreen_create_bind_group(*fixture.pipeline, Stencil_View_Resources.{
            tStencil = tiny.view,
        });
        msdfcheck(!mismatch_ok, "float view unexpectedly bound to the uint tStencil");
        ogpu.destroy_texture(*tiny);
    }

    target, target_ok := ogpu.create_offscreen_target(gpu, .{ width = 640, height = 480 });
    if !msdfcheck(target_ok, "fixture target failed") return false;
    defer ogpu.destroy_offscreen_target(*target);

    stencil_view := ogpu.Texture_View.{
        device = device, view = native_view,
        format = .Depth24PlusStencil8, sample_type = .Uint,
    };
    fixture_group, fixture_group_ok := ogpu.fullscreen_create_bind_group(*fixture.pipeline, Stencil_View_Resources.{
        tStencil = stencil_view,
    });
    if !msdfcheck(fixture_group_ok, "fixture stencil bind group failed") return false;
    fixture.group = fixture_group;
    defer ogpu.destroy_bind_group(*fixture.group);

    status := ogpu.renderer_render_scene(*renderer, *scene, *camera, *target,
                                         post_render = smoke_fixture_post,
                                         userdata = cast(*void) *fixture);
    msdfcheck(status == .DRAWN, "fixture render status % != DRAWN", cast(s32) status);

    pixels := webgpu_read_texture(instance, device, queue, target.texture, target.width, target.height);
    defer array_free(pixels);

    error_type, message := webgpu_pop_error_scope(instance, device);
    msdfcheck(error_type == .NoError, "fixture validation: %: %", error_type, message);

    center := smoke_pixel(pixels, target.width, target.width / 2, target.height / 2);
    msdfcheck(smoke_palette_near(center, 3),
              "fixture center is (%, %, %), expected palette[3] (153, 102, 230)",
              center[0], center[1], center[2]);
    corner := smoke_pixel(pixels, target.width, 4, 4);
    msdfcheck(smoke_palette_near(corner, 0),
              "fixture corner is (%, %, %), expected palette[0] (15, 15, 15)",
              corner[0], corner[1], corner[2]);
    return true;
}

// Stencil state on a depth-only renderer: drawn unmasked (fallback).
smoke_check_fallback :: (instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) -> bool {
    renderer: ogpu.Renderer;
    if !msdfcheck(ogpu.init_renderer(*renderer, .{
        device = device, queue = queue, format = .RGBA8Unorm,
    }), "fallback renderer init failed") return false;
    defer ogpu.destroy_renderer(*renderer);
    msdfcheck(renderer.depth_format == .Depth24Plus && !renderer.stencil_enabled,
              "fallback renderer format/enabled are % / %", renderer.depth_format, renderer.stencil_enabled);

    camera: ogpu.Camera;
    ogpu.init_camera(*camera, .{ aspect = 640.0 / 480.0, fov_degrees = 45 });
    ogpu.set_position(*camera.transform, .{ 0, 0, 3 });
    ogpu.look_at(*camera, .{});
    defer ogpu.deinit_camera(*camera);

    scene: ogpu.Transform;
    ogpu.init_transform(*scene);
    defer ogpu.deinit_transform(*scene);

    gpu := *renderer.gpu;
    quad, quad_ok := ogpu.create_quad(gpu, .{ size = 2 });
    if !msdfcheck(quad_ok, "fallback quad failed") return false;
    defer ogpu.destroy_geometry(*quad);

    bytes, loaded := load_asset(STENCIL_SCENE_SHADER);
    defer array_free(bytes);
    shader: ogpu.Shader;
    shader_ok := msdfcheck(loaded && ogpu.init_shader(*shader, gpu, .{
        label = "stencil-fallback-shader", code = cast(string) bytes,
        layouts = *renderer.engine_layouts, cache = *renderer.layout_cache,
    }), "fallback shader init failed");
    defer ogpu.destroy_shader(*shader);
    if !shader_ok return false;

    uniforms, uniforms_ok := ogpu.create_uniform_buffer(gpu, 16);
    if !msdfcheck(uniforms_ok, "fallback uniform failed") return false;
    defer ogpu.destroy_uniform_buffer(*uniforms);
    payload: [4] float32 = .[1, 1, 1, 1];
    payload_bytes: [] u8;
    payload_bytes.data = cast(*u8) payload.data;
    payload_bytes.count = 16;
    ogpu.write_uniform_buffer(gpu, *uniforms, payload_bytes);

    group, group_ok := ogpu.create_bind_group(*shader, 0, Stencil_Resources.{ uniforms = uniforms });
    if !msdfcheck(group_ok, "fallback bind group failed") return false;
    defer ogpu.destroy_bind_group(*group);

    state := ogpu.Mesh_State.{};
    state.stencil_front = .{ enabled = true, compare = .Equal };
    mesh, mesh_ok := ogpu.create_mesh(.{
        label = "stencil-fallback-quad", geometry = *quad, shader = *shader,
        state = state, stencil_ref = 2, frustum_culled = false,
    });
    if !msdfcheck(mesh_ok, "fallback mesh failed") return false;
    defer ogpu.destroy_mesh(mesh);
    mesh.bind_groups[0] = group;
    ogpu.set_parent(*mesh.transform, *scene);

    target, target_ok := ogpu.create_offscreen_target(gpu, .{ width = 320, height = 240 });
    if !msdfcheck(target_ok, "fallback target failed") return false;
    defer ogpu.destroy_offscreen_target(*target);

    status := ogpu.renderer_render_scene(*renderer, *scene, *camera, *target);
    msdfcheck(status == .DRAWN, "fallback render status % != DRAWN", cast(s32) status);

    pixels := webgpu_read_texture(instance, device, queue, target.texture, target.width, target.height);
    defer array_free(pixels);
    center := smoke_pixel(pixels, target.width, target.width / 2, target.height / 2);
    // Drawn unmasked: lit white quad, far brighter than the black clear.
    msdfcheck(center[0] > 60 && center[1] > 60 && center[2] > 60,
              "fallback center is (%, %, %), expected the unmasked quad",
              center[0], center[1], center[2]);
    return true;
}

// --- geometry + layout identity ---

smoke_check_geometry :: (demo: *Stencil_Demo) {
    gpu := *demo.renderer.gpu;

    torus := demo.torus_geometry;
    msdfcheck(torus.vertex_count == 65 * 13 && torus.index_count == 64 * 12 * 6,
              "torus counts are % verts / % indices, expected 845 / 4608",
              torus.vertex_count, torus.index_count);
    msdfcheck(abs(torus.bounds.max.x - 0.56) < 0.02 && abs(torus.bounds.min.x + 0.56) < 0.02 &&
              abs(torus.bounds.max.y - 0.14) < 0.02 && abs(torus.bounds.min.y + 0.14) < 0.02 &&
              abs(torus.bounds.max.z - 0.56) < 0.02,
              "torus bounds are x %..% y %..% z %..%, expected ±0.56 / ±0.14",
              torus.bounds.min.x, torus.bounds.max.x, torus.bounds.min.y, torus.bounds.max.y,
              torus.bounds.min.z, torus.bounds.max.z);

    cone := demo.cone_geometry;
    msdfcheck(cone.vertex_count == 49 * 6 && cone.index_count == 48 * (1 + 2) * 2 * 3,
              "cone counts are % verts / % indices, expected 294 / 864",
              cone.vertex_count, cone.index_count);
    msdfcheck(abs(cone.bounds.max.y - 0.4) < 0.001 && abs(cone.bounds.min.y + 0.4) < 0.001 &&
              abs(cone.bounds.max.x - 0.4) < 0.001,
              "cone bounds are y %..% x-max %, expected ±0.4 (pointed apex at +0.4)",
              cone.bounds.min.y, cone.bounds.max.y, cone.bounds.max.x);

    _, bad_torus := ogpu.create_torus(gpu, .{ radial_subdivisions = 2 });
    msdfcheck(!bad_torus, "torus with 2 radial subdivisions unexpectedly succeeded");
    _, bad_cone := ogpu.create_cone(gpu, .{ height = 0 });
    msdfcheck(!bad_cone, "cone with zero height unexpectedly succeeded");
    _, huge_torus := ogpu.create_torus(gpu, .{ radial_subdivisions = 300, body_subdivisions = 300 });
    msdfcheck(!huge_torus, "oversized torus unexpectedly succeeded");
}

smoke_check_layout_identity :: (demo: *Stencil_Demo) {
    cache := *demo.renderer.layout_cache;
    float_entry := ogpu.Bind_Group_Entry.{
        binding = 0, visibility = .Fragment, resource_kind = .TEXTURE_2D,
        texture_sample_type = .Float,
    };
    uint_entry := float_entry;
    uint_entry.texture_sample_type = .Uint;

    float_layout, float_ok := ogpu.intern_bind_group_layout(cache, 0, .[float_entry]);
    uint_layout, uint_ok := ogpu.intern_bind_group_layout(cache, 0, .[uint_entry]);
    again, again_ok := ogpu.intern_bind_group_layout(cache, 0, .[float_entry]);
    msdfcheck(float_ok && uint_ok && again_ok, "sample-type layout interning failed");
    msdfcheck(float_layout != uint_layout, "float and uint texture layouts interned to the same layout");
    msdfcheck(float_layout == again, "identical float entry did not reuse the interned layout");
}

// --- full scene ---

smoke_check_scene :: (demo: *Stencil_Demo, target: ogpu.Offscreen_Target,
                      instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    msdfcheck(demo.mesh_count == 29, "demo built % meshes, expected 29", demo.mesh_count);
    msdfcheck(demo.material_count == STENCIL_MATERIAL_COUNT && demo.material_writes == STENCIL_MATERIAL_COUNT,
              "demo materials are %/% pairs, % writes", demo.material_count, STENCIL_MATERIAL_COUNT,
              demo.material_writes);
    msdfcheck(demo.renderer.depth_format == .Depth24PlusStencil8 && demo.renderer.stencil_enabled,
              "demo renderer format % stencil %", demo.renderer.depth_format, demo.renderer.stencil_enabled);

    pixels := smoke_render(demo, *target, instance, device, queue, 0, 0);
    defer array_free(pixels);
    msdfcheck(demo.renderer.queue.count == 29,
              "stencil-on queue has % meshes, expected 29", demo.renderer.queue.count);
    smoke_write_preview(pixels, target.width, target.height, "ogpu_stencil_smoke_scene.png");

    // Materials are written once at init; a steady scene frame issues no
    // writes and only rebinds the shared group slots as sort order changes.
    writes := demo.material_writes;
    sets_before := demo.renderer.bind_group_sets;
    blits_before := demo.stencil_blits;
    overlays_before := demo.overlay_passes;
    steady := smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(steady);
    scene_sets := demo.renderer.bind_group_sets - sets_before;
    msdfcheck(demo.material_writes == writes,
              "steady frames wrote materials (% -> %)", writes, demo.material_writes);
    msdfcheck(scene_sets <= 22,
              "steady scene frame set % user bind groups, expected at most 22", scene_sets);
    msdfcheck(demo.stencil_blits == blits_before && demo.overlay_passes == overlays_before + 1,
              "scene frame ran % blits and % overlays (expected 0 and 1)",
              demo.stencil_blits - blits_before, demo.overlay_passes - overlays_before);

    // Stencil view at rest: corner is palette 0, center is one of the refs.
    demo.gui.params.view = .STENCIL_BUFFER;
    debug := smoke_render(demo, *target, instance, device, queue, 0, 0);
    // The debug view only needs the frame and window masks.
    msdfcheck(demo.renderer.queue.count == 18,
              "stencil-view queue has % meshes, expected 18", demo.renderer.queue.count);
    msdfcheck(demo.stencil_blits == blits_before + 1 && demo.overlay_passes == overlays_before + 2,
              "stencil frame ran % blits and % overlays (expected 1 and 1)",
              demo.stencil_blits - blits_before, demo.overlay_passes - overlays_before);
    corner := smoke_pixel(debug, target.width, 4, 4);
    msdfcheck(smoke_palette_near(corner, 0),
              "stencil-view corner is (%, %, %), expected palette[0]", corner[0], corner[1], corner[2]);
    center := smoke_pixel(debug, target.width, target.width / 2, target.height / 2);
    center_ref := false;
    for entry: 1..4 {
        if smoke_palette_near(center, cast(s32) entry) center_ref = true;
    }
    msdfcheck(center_ref, "stencil-view center is (%, %, %), expected a world palette colour",
              center[0], center[1], center[2]);
    smoke_write_preview(debug, target.width, target.height, "ogpu_stencil_smoke_view.png");
    array_free(debug);

    // Stencil off: windows hide (queue 25) and the debug view is all zero.
    demo.gui.params.stencil = false;
    stencil_apply_stencil(demo);
    off := smoke_render(demo, *target, instance, device, queue, 0, 0);
    msdfcheck(demo.renderer.queue.count == 14,
              "stencil-off debug queue has % meshes, expected 14 (frame only)", demo.renderer.queue.count);
    off_center := smoke_pixel(off, target.width, target.width / 2, target.height / 2);
    msdfcheck(smoke_palette_near(off_center, 0),
              "stencil-off view center is (%, %, %), expected palette[0] throughout",
              off_center[0], off_center[1], off_center[2]);
    array_free(off);

    // Back on: references return.
    demo.gui.params.stencil = true;
    stencil_apply_stencil(demo);
    demo.gui.params.view = .SCENE;
    back := smoke_render(demo, *target, instance, device, queue, 0, 0);
    msdfcheck(demo.renderer.queue.count == 29,
              "stencil-back-on queue has % meshes, expected 29", demo.renderer.queue.count);
    array_free(back);
}

smoke_check_references :: (demo: *Stencil_Demo, target: ogpu.Offscreen_Target,
                           instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    room := demo.worlds[0].room;
    warm := smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(warm);
    misses := demo.renderer.pipelines.misses;

    normalized := ogpu.set_stencil_ref(room, 300);
    msdfcheck(normalized == 44 && room.stencil_ref == 44,
              "set_stencil_ref(300) gave % (mesh %), expected 44", normalized, room.stencil_ref);
    frame := smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(frame);
    msdfcheck(demo.renderer.pipelines.misses == misses,
              "reference-only change built pipelines (misses % -> %)", misses, demo.renderer.pipelines.misses);

    ogpu.set_stencil_ref(room, 1);
    frame = smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(frame);

    window := demo.windows[0];
    ogpu.set_stencil_ref(window, 0);
    frame = smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(frame);
    msdfcheck(demo.renderer.pipelines.misses == misses,
              "transition back to reference 0 built pipelines (misses %)", demo.renderer.pipelines.misses);
    ogpu.set_stencil_ref(window, 1);
}

// --- GUI + lifecycle ---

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

smoke_check_gui :: (demo: *Stencil_Demo, target: ogpu.Offscreen_Target,
                    instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    input: Stencil_Input;
    defer array_free(input.events);

    warm := smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(warm);

    pane := demo.gui.pane_rect;
    msdfcheck(pane.w > 0 && pane.x + pane.w <= target.width && pane.y >= 0,
              "pane rect % does not fit the frame", pane);
    msdfcheck(demo.gui.stencil_rect.w == 0,
              "collapsed pane unexpectedly laid out the stencil checkbox (rect %)", demo.gui.stencil_rect);

    // Expand via the header row at the top of the pane.
    header_x := pane.x + pane.w / 2;
    header_y := pane.y + 10;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, header_x, header_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, header_x, header_y), 480, true);
    expanded := smoke_render(demo, *target, instance, device, queue, 0, 0);
    array_free(expanded);
    msdfcheck(demo.gui.stencil_rect.w > 0 && demo.gui.spin_rect.w > 20,
              "expanded pane rects are stencil % spin %", demo.gui.stencil_rect, demo.gui.spin_rect);

    // Spin drag in both directions over separate rendered frames.
    spin_rect := demo.gui.spin_rect;
    spin_y := spin_rect.y + spin_rect.h / 2;
    hi_x := spin_rect.x + (spin_rect.w * 85) / 100;
    lo_x := spin_rect.x + (spin_rect.w * 15) / 100;

    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, hi_x, spin_y, buttons = 1), 480, true);
    high_frame := smoke_render(demo, *target, instance, device, queue, 0.016, 0.016);
    array_free(high_frame);
    spin_high := demo.gui.params.spin;
    rotation_high := demo.cube.rotation.y;

    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, lo_x, spin_y, buttons = 1), 480, true);
    low_frame := smoke_render(demo, *target, instance, device, queue, 0.032, 0.016);
    array_free(low_frame);
    spin_low := demo.gui.params.spin;
    msdfcheck(spin_high > 1.2 && spin_low < 0.8 && spin_low < spin_high,
              "spin drag gave % then %, expected high then low", spin_high, spin_low);
    msdfcheck(demo.cube.rotation.y > rotation_high,
              "cube did not keep turning while dragging (rotation % -> %)",
              rotation_high, demo.cube.rotation.y);

    // Move-and-release in one batch applies the release endpoint.
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, hi_x, spin_y), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, lo_x, spin_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, hi_x, spin_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, hi_x, spin_y), 480, true);
    batch_frame := smoke_render(demo, *target, instance, device, queue, 0.048, 0.016);
    array_free(batch_frame);
    msdfcheck(demo.gui.params.spin > 1.2 && input.owner == .NONE,
              "move+release batch gave spin % owner %, expected high spin released",
              demo.gui.params.spin, cast(s32) input.owner);

    // Capture loss clears the press without applying the loss position:
    // press high, move low without rendering (feed only), then lose capture
    // far away — the value must stay at the press position.
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, hi_x, spin_y, buttons = 1), 480, true);
    pressed := smoke_render(demo, *target, instance, device, queue, 0.064, 0.016);
    array_free(pressed);
    spin_pressed := demo.gui.params.spin;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, lo_x, spin_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.LOST_CAPTURE, 10, 470), 480, true);
    msdfcheck(input.owner == .NONE, "capture loss left owner %", cast(s32) input.owner);
    msdfcheck(abs(demo.gui.params.spin - spin_pressed) < 0.05,
              "capture loss applied a release position (spin % -> %)", spin_pressed, demo.gui.params.spin);

    // Stencil checkbox toggles the windows.
    box := demo.gui.stencil_rect;
    box_x := box.x + box.w / 2;
    box_y := box.y + box.h / 2;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, box_x, box_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, box_x, box_y), 480, true);
    msdfcheck(!demo.gui.params.stencil && !demo.windows[0].visible,
              "checkbox click did not turn stencil off (params % visible %)",
              demo.gui.params.stencil, demo.windows[0].visible);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, box_x, box_y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, box_x, box_y), 480, true);
    msdfcheck(demo.gui.params.stencil && demo.windows[0].visible,
              "second checkbox click did not turn stencil back on");

    // Camera press outside the pane still orbits, and the pose from this
    // frame's input is visible on the first drawn frame.
    camera_before := demo.camera.transform.position;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 40, 430, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, 90, 420, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, 90, 420), 480, true);
    first_orbit := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(first_orbit);
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "camera input was not applied on the first drawn frame");
    for settle: 0..23 {
        settled := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
        array_free(settled);
    }
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "camera press outside the pane did not orbit");

    // Wheel over the pane does not dolly; wheel outside does.
    camera_before = demo.camera.transform.position;
    wheel := smoke_pointer(.WHEEL, header_x, header_y);
    wheel.wheel_delta = 120;
    stencil_input_pointer_event(demo, *input, wheel, 480, true);
    pane_frame := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(pane_frame);
    msdfcheck(!camera_moved_by(demo.camera.transform.position, camera_before, 0.01),
              "wheel over the pane dollied the camera");

    wheel_out := smoke_pointer(.WHEEL, 60, 60);
    wheel_out.wheel_delta = -120;
    stencil_input_pointer_event(demo, *input, wheel_out, 480, true);
    out_frame := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(out_frame);
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "wheel outside the pane did not dolly");

    // Resize with the debug view active: first frame releases the stale
    // pair, samples the new attachment and reuses the fullscreen pipeline.
    demo.gui.params.view = .STENCIL_BUFFER;
    small, small_ok := ogpu.create_offscreen_target(*demo.renderer.gpu, .{ width = 320, height = 240 });
    if msdfcheck(small_ok, "resize target failed") {
        defer ogpu.destroy_offscreen_target(*small);
        pipeline_builds := demo.view.pipeline_builds;
        view_builds := demo.view.view_builds;
        group_builds := demo.view.group_builds;
        msdfcheck(stencil_demo_resize(demo, 320, 240), "demo resize failed");
        resized := smoke_render(demo, *small, instance, device, queue, 0.08, 0);
        resized_center := smoke_pixel(resized, 320, 160, 120);
        any_ref := false;
        for entry: 1..4 {
            if smoke_palette_near(resized_center, cast(s32) entry) any_ref = true;
        }
        msdfcheck(any_ref, "resized stencil view center is (%, %, %), expected a world palette colour",
                  resized_center[0], resized_center[1], resized_center[2]);
        msdfcheck(demo.view.pipeline_builds == pipeline_builds,
                  "size-only resize rebuilt the fullscreen pipeline");
        msdfcheck(demo.view.view_builds == view_builds + 1 && demo.view.group_builds == group_builds + 1,
                  "resize built % views / % groups, expected one pair",
                  demo.view.view_builds - view_builds, demo.view.group_builds - group_builds);
        revision := demo.view.revision;
        texture := demo.view.texture;
        again := smoke_render(demo, *small, instance, device, queue, 0.08, 0);
        array_free(again);
        msdfcheck(demo.view.revision == revision && demo.view.texture == texture &&
                  demo.view.view_builds == view_builds + 1,
                  "repeat debug frame rebuilt the view (revision % -> %)", revision, demo.view.revision);
        array_free(resized);
        msdfcheck(stencil_demo_resize(demo, target.width, target.height), "restore resize failed");

        // Hidden across an attachment change: the stale pair from the last
        // selection is released without waiting for the view again.
        demo.gui.params.view = .SCENE;
        hidden_frame := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
        array_free(hidden_frame);
        demo.gui.params.view = .STENCIL_BUFFER;
        rebuilt := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
        array_free(rebuilt);
        if !msdfcheck(demo.view.built, "stencil view did not rebuild before the hidden resize") return;
        demo.gui.params.view = .SCENE;
        array_free(smoke_render(demo, *target, instance, device, queue, 0.08, 0));
        releases := demo.view.releases;
        msdfcheck(stencil_demo_resize(demo, 320, 240), "hidden resize failed");
        hidden := smoke_render(demo, *small, instance, device, queue, 0.08, 0);
        array_free(hidden);
        msdfcheck(!demo.view.built && demo.view.releases == releases + 1,
                  "hidden resize left the old sampled view alive (% built, % releases)",
                  demo.view.built, demo.view.releases - releases);
        msdfcheck(stencil_demo_resize(demo, target.width, target.height), "second restore resize failed");

        // Selecting again lazily builds one pair for the current attachment.
        demo.gui.params.view = .STENCIL_BUFFER;
        selected := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
        array_free(selected);
        msdfcheck(demo.view.built && demo.view.texture == ogpu.renderer_depth_texture(*demo.renderer),
                  "reselecting the stencil view did not build the current pair");
    }
    demo.gui.params.view = .SCENE;

    // Suspension keeps state and draws nothing; orbit input queued while
    // suspended is retained and applied on the first drawn frame.
    stencil_demo_resize(demo, 0, 0);
    msdfcheck(stencil_demo_update(demo, 0.08, 0, *target) == .SUSPENDED,
              "zero-size update did not suspend");
    camera_before = demo.camera.transform.position;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 40, 430, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, 80, 430, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, 80, 430), 480, true);
    stencil_demo_resize(demo, target.width, target.height);
    resumed := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(resumed);
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "orbit input queued while suspended was lost");
}

// The menu path a desktop user takes: expand, open `view`, choose an entry,
// and read the colour target outside the pane on the first rendered frame.
smoke_check_selector :: (demo: *Stencil_Demo, target: ogpu.Offscreen_Target,
                         instance: WGPUInstance, device: WGPUDevice, queue: WGPUQueue) {
    input: Stencil_Input;
    defer array_free(input.events);

    demo.gui.params.view = .SCENE;
    demo.gui.params.stencil = true;
    stencil_apply_stencil(demo);
    warm := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(warm);

    rect := demo.gui.view_rect;
    if !msdfcheck(rect.w > 20 && rect.h > 0, "view row was not laid out (rect %)", rect) return;

    // Open the menu above the selector and choose "stencil buffer".
    smoke_click(demo, *input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    open := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(open);
    row := stencil_gui_popup_row_height(demo);
    msdfcheck(demo.gui.popup_valid && demo.gui.popup_rect.h >= 2 * row,
              "view menu rect % is not sized for two rows", demo.gui.popup_rect);

    smoke_click(demo, *input, demo.gui.popup_rect.x + demo.gui.popup_rect.w / 2,
                stencil_gui_popup_row_y(demo, 1));
    chosen := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    defer array_free(chosen);
    msdfcheck(demo.gui.params.view == .STENCIL_BUFFER && !demo.gui.popup_valid,
              "menu click gave view % (popup %)", cast(s32) demo.gui.params.view, demo.gui.popup_valid);

    center := smoke_pixel(chosen, target.width, target.width / 2, target.height / 2);
    center_ref := false;
    for entry: 1..4 {
        if smoke_palette_near(center, cast(s32) entry) center_ref = true;
    }
    msdfcheck(center_ref, "first stencil frame center is (%, %, %), expected a world palette colour",
              center[0], center[1], center[2]);
    corner := smoke_pixel(chosen, target.width, 4, 4);
    msdfcheck(smoke_palette_near(corner, 0),
              "first stencil frame corner is (%, %, %), expected palette[0]",
              corner[0], corner[1], corner[2]);
    msdfcheck(smoke_rect_bright(chosen, target.width, demo.gui.view_rect) > 3,
              "the selected view label was not drawn on the first stencil frame");
    msdfcheck(demo.view.built, "stencil frame did not build the sampled view");

    // Back to the scene: shading returns on the next frame.
    rect = demo.gui.view_rect;
    smoke_click(demo, *input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    array_free(smoke_render(demo, *target, instance, device, queue, 0.08, 0));
    smoke_click(demo, *input, demo.gui.popup_rect.x + demo.gui.popup_rect.w / 2,
                stencil_gui_popup_row_y(demo, 0));
    scene := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    defer array_free(scene);
    scene_center := smoke_pixel(scene, target.width, target.width / 2, target.height / 2);
    scene_palette := false;
    for entry: 0..4 {
        if smoke_palette_near(scene_center, cast(s32) entry) scene_palette = true;
    }
    msdfcheck(demo.gui.params.view == .SCENE && !demo.gui.popup_valid,
              "second menu click gave view % (popup %)", cast(s32) demo.gui.params.view,
              demo.gui.popup_valid);
    msdfcheck(!scene_palette, "scene center is (%, %, %), still the stencil palette",
              scene_center[0], scene_center[1], scene_center[2]);

    // Choosing the already active option closes the menu and changes nothing.
    rect = demo.gui.view_rect;
    smoke_click(demo, *input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    array_free(smoke_render(demo, *target, instance, device, queue, 0.08, 0));
    smoke_click(demo, *input, demo.gui.popup_rect.x + demo.gui.popup_rect.w / 2,
                stencil_gui_popup_row_y(demo, 0));
    array_free(smoke_render(demo, *target, instance, device, queue, 0.08, 0));
    msdfcheck(demo.gui.params.view == .SCENE && !demo.gui.popup_valid,
              "selecting the active option did not close the menu");

    // A primary press outside dismisses the menu; the same gesture still
    // orbits the camera.
    rect = demo.gui.view_rect;
    smoke_click(demo, *input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    array_free(smoke_render(demo, *target, instance, device, queue, 0.08, 0));
    camera_before := demo.camera.transform.position;
    stencil_input_pointer_event(demo, *input, smoke_pointer(.DOWN, 40, 430, buttons = 1), 480, true);
    dismiss := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(dismiss);
    msdfcheck(!demo.gui.popup_valid && demo.gui.params.view == .SCENE,
              "outside press did not dismiss the menu");
    stencil_input_pointer_event(demo, *input, smoke_pointer(.MOVE, 100, 410, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, *input, smoke_pointer(.UP, 100, 410), 480, true);
    for settle: 0..11 {
        settled := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
        array_free(settled);
    }
    msdfcheck(camera_moved(demo.camera.transform.position, camera_before),
              "the gesture that dismissed the menu did not orbit the camera");

    // Reopen after a resize: the pane moved and the menu still works.
    small, small_ok := ogpu.create_offscreen_target(*demo.renderer.gpu, .{ width = 320, height = 240 });
    if msdfcheck(small_ok, "selector resize target failed") {
        defer ogpu.destroy_offscreen_target(*small);
        msdfcheck(stencil_demo_resize(demo, 320, 240), "selector resize failed");
        sized := smoke_render(demo, *small, instance, device, queue, 0.08, 0);
        array_free(sized);
        pane := demo.gui.pane_rect;
        msdfcheck(pane.x == 320 - GUI_PANE_WIDTH - 8,
                  "pane x is %, expected % after resize", pane.x, 320 - GUI_PANE_WIDTH - 8);

        rect = demo.gui.view_rect;
        smoke_click(demo, *input, rect.x + rect.w / 2, rect.y + rect.h / 2);
        array_free(smoke_render(demo, *small, instance, device, queue, 0.08, 0));
        msdfcheck(demo.gui.popup_valid, "view menu did not reopen after resize");
        smoke_click(demo, *input, demo.gui.popup_rect.x + demo.gui.popup_rect.w / 2,
                    stencil_gui_popup_row_y(demo, 1));
        resized := smoke_render(demo, *small, instance, device, queue, 0.08, 0);
        resized_center := smoke_pixel(resized, 320, 160, 120);
        any_ref := false;
        for entry: 1..4 {
            if smoke_palette_near(resized_center, cast(s32) entry) any_ref = true;
        }
        msdfcheck(demo.gui.params.view == .STENCIL_BUFFER && any_ref,
                  "resize menu selection gave view % and center (%, %, %)",
                  cast(s32) demo.gui.params.view, resized_center[0], resized_center[1],
                  resized_center[2]);
        array_free(resized);
        msdfcheck(stencil_demo_resize(demo, target.width, target.height), "selector restore failed");
    }

    demo.gui.params.view = .SCENE;
    stencil_apply_view(demo);
    final := smoke_render(demo, *target, instance, device, queue, 0.08, 0);
    array_free(final);
}

smoke_click :: (demo: *Stencil_Demo, input: *Stencil_Input, x, y: s32) {
    stencil_input_pointer_event(demo, input, smoke_pointer(.DOWN, x, y, buttons = 1), 480, true);
    stencil_input_pointer_event(demo, input, smoke_pointer(.UP, x, y), 480, true);
}

// Bright pixels inside a rect, used to confirm the selector drew its label.
smoke_rect_bright :: (pixels: [] u8, width: s32, rect: Mu.Rect) -> s64 {
    bright: s64;
    y := max(rect.y, 0);
    while y < rect.y + rect.h {
        x := max(rect.x, 0);
        while x < rect.x + rect.w {
            pixel := smoke_pixel(pixels, width, x, y);
            if pixel[0] > 180 && pixel[1] > 180 && pixel[2] > 180 bright += 1;
            x += 1;
        }
        y += 1;
    }
    return bright;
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

smoke_check_callback_failure :: (demo: *Stencil_Demo, target: ogpu.Offscreen_Target) {
    submits_before := demo.renderer.submits;
    status := ogpu.renderer_render_scene(*demo.renderer, *demo.scene, *demo.camera, *target,
                                         post_render = smoke_fail_post);
    msdfcheck(status == .FAILED, "failing post-render gave status %, expected FAILED", cast(s32) status);
    msdfcheck(demo.renderer.submits == submits_before,
              "failing post-render still submitted (% -> %)", submits_before, demo.renderer.submits);
}

smoke_check_partial_init :: (device: WGPUDevice, queue: WGPUQueue) {
    partial: Stencil_Demo;
    ok := stencil_demo_init(*partial, .{ device = device, queue = queue, format = .RGBA8Unorm },
                            64, 48, shader_path = "assets/ogpu/stencil/does-not-exist.wgsl");
    msdfcheck(!ok, "missing scene shader unexpectedly initialized");
    stencil_demo_deinit(*partial);
}
