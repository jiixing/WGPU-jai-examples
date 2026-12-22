// Scene composition for ogpu-stencil, following the upstream Stencil.js:
// a rotating open cube whose four sides are stencil windows onto four
// overlapping worlds, drawn frame → masks → worlds by render order.

#import "Basic";
#import "Math";
#import "Extensions/Assets";
#import "Extensions/WebGPU";
support :: #import "Example_Support";
ogpu :: #import "OGPU";

STENCIL_SCENE_SHADER :: "assets/ogpu/stencil/scene.wgsl";
STENCIL_CLEAR :: WGPUColor.{ r = 0.07, g = 0.07, b = 0.08, a = 1 };
STENCIL_FRAME_COLOR: [3] float = .[0.88, 0.87, 0.84];

STENCIL_WORLD_ROOM: [4][3] float = .[
    float.[0.95, 0.55, 0.3],
    float.[0.25, 0.7, 0.75],
    float.[0.6, 0.4, 0.9],
    float.[0.5, 0.8, 0.35],
];

STENCIL_WORLD_OBJECT: [4][3] float = .[
    float.[1.0, 0.9, 0.55],
    float.[0.9, 0.97, 1.0],
    float.[1.0, 0.65, 0.9],
    float.[0.97, 1.0, 0.75],
];

Stencil_Resources :: struct {
    uniforms: ogpu.Uniform_Buffer;
}

// One material pair per distinct colour: frame, windows, four rooms, four
// object sets. Meshes borrow these, so steady frames issue no material
// writes and the shared groups rebind far less often.
STENCIL_MATERIAL_COUNT :: 10;
STENCIL_MATERIAL_FRAME :: 0;
STENCIL_MATERIAL_WINDOW :: 1;
STENCIL_MATERIAL_ROOM :: 2;
STENCIL_MATERIAL_OBJECT :: 6;

Stencil_World :: struct {
    pivot: ogpu.Transform;
    room: *ogpu.Mesh;
    parts: [5] *ogpu.Mesh;
    part_count: s64;
}

Stencil_Demo :: struct {
    renderer: ogpu.Renderer;
    camera: ogpu.Camera;
    orbit: ogpu.Orbit;
    scene: ogpu.Transform;
    cube: ogpu.Transform;
    shader: ogpu.Shader;
    unit_box: ogpu.Geometry;
    quad: ogpu.Geometry;
    room_box: ogpu.Geometry;
    torus_geometry: ogpu.Geometry;
    cone_geometry: ogpu.Geometry;
    sphere_geometry: ogpu.Geometry;
    small_box: ogpu.Geometry;
    windows: [4] *ogpu.Mesh;
    worlds: [4] Stencil_World;
    meshes: [29] *ogpu.Mesh;
    mesh_count: s64;
    uniforms: [STENCIL_MATERIAL_COUNT] ogpu.Uniform_Buffer;
    groups: [STENCIL_MATERIAL_COUNT] ogpu.Bind_Group;
    material_count: s64;
    material_writes: s64;
    overlay_passes: s64;
    stencil_blits: s64;
    gui: Stencil_Gui;
    view: Stencil_View;
    width: s32;
    height: s32;
    resize_width: s32;
    resize_height: s32;
    suspended := true;
}

// Caller owns stable storage and calls stencil_demo_deinit even on failure.
// The caller owns the native validation scope around this call (the GUI
// renderer contract): push before, pop afterwards, fail on any report.
stencil_demo_init :: (demo: *Stencil_Demo, options: ogpu.Renderer_Options, width, height: s32,
                      shader_path := STENCIL_SCENE_SHADER) -> bool {
    demo.* = .{};

    options := options;
    options.stencil = true;
    if !ogpu.init_renderer(*demo.renderer, options) return false;
    ogpu.renderer_set_clear_color(*demo.renderer, STENCIL_CLEAR);

    aspect: float = 1.0;
    if width > 0 && height > 0 aspect = cast(float) width / cast(float) height;
    ogpu.init_camera(*demo.camera, .{ aspect = aspect, fov_degrees = 40 });
    ogpu.set_position(*demo.camera.transform, .{ 3.2, 1.6, 4.2 });
    ogpu.look_at(*demo.camera, .{});
    ogpu.init_orbit(*demo.orbit, *demo.camera);

    ogpu.init_transform(*demo.scene);
    ogpu.init_transform(*demo.cube);
    if !ogpu.set_parent(*demo.cube, *demo.scene) return false;

    gpu := *demo.renderer.gpu;
    geometries_ok := true;
    demo.unit_box, geometries_ok = ogpu.create_box(gpu, .{ size = 1 });
    if !geometries_ok return false;
    demo.quad, geometries_ok = ogpu.create_quad(gpu, .{ size = 2 });
    if !geometries_ok return false;
    demo.room_box, geometries_ok = ogpu.create_box(gpu, .{ size = 1.96 });
    if !geometries_ok return false;
    demo.torus_geometry, geometries_ok = ogpu.create_torus(gpu, .{ radius = 0.42, thickness = 0.14, radial_subdivisions = 64 });
    if !geometries_ok return false;
    demo.cone_geometry, geometries_ok = ogpu.create_cone(gpu, .{ bottom_radius = 0.4, height = 0.8, radial_subdivisions = 48 });
    if !geometries_ok return false;
    demo.sphere_geometry, geometries_ok = ogpu.create_sphere(gpu, .{ radius = 0.2, subdivisions_axis = 32 });
    if !geometries_ok return false;
    demo.small_box, geometries_ok = ogpu.create_box(gpu, .{ size = 0.6 });
    if !geometries_ok return false;

    bytes, loaded := load_asset(shader_path);
    defer array_free(bytes);
    if !loaded || bytes.count == 0 {
        log_error("OGPU Stencil: missing or empty shader '%'", shader_path);
        return false;
    }
    if !ogpu.init_shader(*demo.shader, gpu, .{
        label = "stencil-scene", code = cast(string) bytes,
        layouts = *demo.renderer.engine_layouts, cache = *demo.renderer.layout_cache,
    }) return false;

    if !stencil_view_init(*demo.view) return false;

    if !stencil_build_materials(demo) return false;
    if !stencil_build_frame(demo) return false;
    if !stencil_build_windows(demo) return false;
    if !stencil_build_worlds(demo) return false;

    if !stencil_gui_init(*demo.gui, options.device, ogpu.renderer_format(*demo.renderer)) return false;

    return stencil_demo_resize(demo, width, height);
}

stencil_demo_deinit :: (demo: *Stencil_Demo) {
    stencil_view_free(*demo.view);
    index := demo.mesh_count;
    while index > 0 {
        index -= 1;
        ogpu.destroy_mesh(demo.meshes[index]);
    }
    // Meshes borrow the material pairs; release them afterwards.
    index = demo.material_count;
    while index > 0 {
        index -= 1;
        ogpu.destroy_bind_group(*demo.groups[index]);
        ogpu.destroy_uniform_buffer(*demo.uniforms[index]);
    }
    ogpu.destroy_geometry(*demo.unit_box);
    ogpu.destroy_geometry(*demo.quad);
    ogpu.destroy_geometry(*demo.room_box);
    ogpu.destroy_geometry(*demo.torus_geometry);
    ogpu.destroy_geometry(*demo.cone_geometry);
    ogpu.destroy_geometry(*demo.sphere_geometry);
    ogpu.destroy_geometry(*demo.small_box);
    stencil_gui_free(*demo.gui);
    for *world: demo.worlds ogpu.deinit_transform(*world.pivot);
    ogpu.deinit_transform(*demo.cube);
    ogpu.deinit_transform(*demo.scene);
    ogpu.deinit_camera(*demo.camera);
    // Drop cached pipelines before the shader and layouts they were built from.
    ogpu.clear_pipeline_registry(*demo.renderer.pipelines);
    ogpu.destroy_shader(*demo.shader);
    ogpu.destroy_renderer(*demo.renderer);
    demo.* = .{};
}

// One drawn frame: GUI evaluation, view/visibility application, orbit and
// animation, then the scene render with the post-render callback inserting
// the stencil view (when selected) and the GUI overlay into the same
// submission. Orbit input is applied before the scene is prepared so the
// new camera pose is visible on the frame after the event.
stencil_demo_update :: (demo: *Stencil_Demo, elapsed: float, delta: float,
                        target: *ogpu.Offscreen_Target = null) -> ogpu.Render_Status {
    if demo.suspended return .SUSPENDED;

    mark := get_temporary_storage_mark();
    defer set_temporary_storage_mark(mark);

    stencil_gui_evaluate(demo);
    stencil_view_sync(demo);
    stencil_apply_view(demo);
    ogpu.update_orbit(*demo.orbit);

    demo.cube.rotation.y += delta * cast(float) demo.gui.params.spin * 0.5;
    for *world, axis: demo.worlds {
        world.pivot.rotation.x = elapsed * (0.4 + 0.15 * cast(float) axis);
        world.pivot.rotation.y = elapsed * (0.7 - 0.1 * cast(float) axis);
    }

    status: ogpu.Render_Status;
    if target {
        status = ogpu.renderer_render_scene(*demo.renderer, *demo.scene, *demo.camera, target,
                                            post_render = stencil_post_render,
                                            userdata = cast(*void) demo);
    } else {
        status = ogpu.renderer_frame(*demo.renderer, *demo.scene, *demo.camera,
                                     post_render = stencil_post_render,
                                     userdata = cast(*void) demo);
    }
    if status != .DRAWN return status;
    if demo.renderer.pipelines.failures != 0 return .FAILED;
    return .DRAWN;
}

stencil_demo_resize :: (demo: *Stencil_Demo, width, height: s32) -> bool {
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

// Stencil on: windows write references and worlds test Equal. Off: windows
// hide, worlds draw plainly everywhere with rooms scaled to nest. Visibility
// lives on the embedded Transform (subtree pruning), matching upstream's
// mesh.visible flag.
stencil_apply_stencil :: (demo: *Stencil_Demo) {
    on := demo.gui.params.stencil;

    for window: demo.windows window.visible = on;

    for world, axis: demo.worlds {
        for part_index: 0..world.part_count - 1 {
            part := world.parts[part_index];
            if part == world.room {
                part.state = ifx on then stencil_inside_room_state() else stencil_room_state();
            } else {
                part.state = ifx on then stencil_inside_state() else ogpu.Mesh_State.{};
            }
        }
        scale: float = ifx on then 1.0 else 1.0 - 0.04 * cast(float) axis;
        ogpu.set_scale(*world.room.transform, .{ scale, scale, scale });
    }
}

// The stencil-buffer view blits the attachment, so the world colour and
// depth draws are invisible work there: hide the four pivots (objects) and
// the four rooms, keeping the frame and the mask windows. Restored on return
// to the scene view.
stencil_apply_view :: (demo: *Stencil_Demo) {
    hidden := demo.gui.params.view == .STENCIL_BUFFER;
    for *world: demo.worlds {
        world.pivot.visible = !hidden;
        world.room.visible = !hidden;
    }
}

#scope_module

stencil_plain_state :: () -> ogpu.Mesh_State {
    return .{};
}

stencil_mask_state :: () -> ogpu.Mesh_State {
    state := ogpu.Mesh_State.{};
    state.write_mask = cast(WGPUColorWriteMask) 0;
    state.depth_write = false;
    state.stencil_front = .{ enabled = true, compare = .Always, pass = .Replace };
    return state;
}

stencil_inside_state :: () -> ogpu.Mesh_State {
    state := ogpu.Mesh_State.{};
    state.stencil_front = .{ enabled = true, compare = .Equal };
    return state;
}

stencil_inside_room_state :: () -> ogpu.Mesh_State {
    state := stencil_inside_state();
    state.cull_mode = .Front;
    return state;
}

stencil_room_state :: () -> ogpu.Mesh_State {
    state := ogpu.Mesh_State.{};
    state.cull_mode = .Front;
    return state;
}

// Ten shared material pairs (frame, windows, four rooms, four objects). Each
// pair is written once; meshes borrow the group built for their colour.
stencil_build_materials :: (demo: *Stencil_Demo) -> bool {
    for slot: 0..STENCIL_MATERIAL_COUNT - 1 {
        color: [3] float;
        if slot == STENCIL_MATERIAL_FRAME color = STENCIL_FRAME_COLOR;
        else if slot == STENCIL_MATERIAL_WINDOW color = .[1, 1, 1];
        else if slot < STENCIL_MATERIAL_OBJECT color = STENCIL_WORLD_ROOM[slot - STENCIL_MATERIAL_ROOM];
        else color = STENCIL_WORLD_OBJECT[slot - STENCIL_MATERIAL_OBJECT];
        if !stencil_create_material(demo, color) return false;
    }
    return true;
}

stencil_create_material :: (demo: *Stencil_Demo, color: [3] float) -> bool {
    gpu := *demo.renderer.gpu;
    index := demo.material_count;

    uniform_ok: bool;
    demo.uniforms[index], uniform_ok = ogpu.create_uniform_buffer(gpu, 16);
    if !uniform_ok return false;

    payload: [4] float32 = .[cast(float32) color[0], cast(float32) color[1], cast(float32) color[2], 1.0];
    payload_bytes: [] u8;
    payload_bytes.data = cast(*u8) payload.data;
    payload_bytes.count = 16;
    if !ogpu.write_uniform_buffer(gpu, *demo.uniforms[index], payload_bytes) {
        ogpu.destroy_uniform_buffer(*demo.uniforms[index]);
        return false;
    }
    demo.material_writes += 1;

    group_ok: bool;
    demo.groups[index], group_ok = ogpu.create_bind_group(*demo.shader, 0, Stencil_Resources.{
        uniforms = demo.uniforms[index],
    });
    if !group_ok {
        ogpu.destroy_uniform_buffer(*demo.uniforms[index]);
        return false;
    }

    demo.material_count += 1;
    return true;
}

// The upstream mesh() helper with a borrowed material slot: one shared
// uniform buffer and group 0 bind group per colour, one mesh per use.
stencil_mesh :: (demo: *Stencil_Demo, label: string, geometry: *ogpu.Geometry,
                 material: s64, state: ogpu.Mesh_State, render_order: s32,
                 stencil_ref: u32) -> *ogpu.Mesh {
    index := demo.mesh_count;
    if index >= demo.meshes.count {
        log_error("OGPU Stencil: mesh slots exhausted");
        return null;
    }

    mesh_ok: bool;
    mesh: *ogpu.Mesh;
    mesh, mesh_ok = ogpu.create_mesh(.{
        label = label,
        geometry = geometry,
        shader = *demo.shader,
        state = state,
        render_order = render_order,
        stencil_ref = stencil_ref,
    });
    if !mesh_ok return null;

    mesh.bind_groups[0] = demo.groups[material];
    demo.meshes[index] = mesh;
    demo.mesh_count += 1;
    return mesh;
}

// Twelve beams plus lid and floor, drawn first so they occlude the masks.
stencil_build_frame :: (demo: *Stencil_Demo) -> bool {
    t: float = 0.07;
    for a: -1..1 {
        if a == 0 continue;
        for b: -1..1 {
            if b == 0 continue;
            af := cast(float) a;
            bf := cast(float) b;

            beam := stencil_mesh(demo, "stencil-frame", *demo.unit_box, STENCIL_MATERIAL_FRAME,
                                 stencil_plain_state(), -2, 0);
            if !beam return false;
            ogpu.set_position(*beam.transform, .{ 0, af, bf });
            ogpu.set_scale(*beam.transform, .{ 2 + t, t, t });
            if !ogpu.set_parent(*beam.transform, *demo.cube) return false;

            beam = stencil_mesh(demo, "stencil-frame", *demo.unit_box, STENCIL_MATERIAL_FRAME,
                                stencil_plain_state(), -2, 0);
            if !beam return false;
            ogpu.set_position(*beam.transform, .{ af, 0, bf });
            ogpu.set_scale(*beam.transform, .{ t, 2 + t, t });
            if !ogpu.set_parent(*beam.transform, *demo.cube) return false;

            beam = stencil_mesh(demo, "stencil-frame", *demo.unit_box, STENCIL_MATERIAL_FRAME,
                                stencil_plain_state(), -2, 0);
            if !beam return false;
            ogpu.set_position(*beam.transform, .{ af, bf, 0 });
            ogpu.set_scale(*beam.transform, .{ t, t, 2 + t });
            if !ogpu.set_parent(*beam.transform, *demo.cube) return false;
        }
    }

    lid := stencil_mesh(demo, "stencil-frame", *demo.unit_box, STENCIL_MATERIAL_FRAME,
                        stencil_plain_state(), -2, 0);
    if !lid return false;
    ogpu.set_position(*lid.transform, .{ 0, 1, 0 });
    ogpu.set_scale(*lid.transform, .{ 2, t * 0.5, 2 });
    if !ogpu.set_parent(*lid.transform, *demo.cube) return false;

    floor := stencil_mesh(demo, "stencil-frame", *demo.unit_box, STENCIL_MATERIAL_FRAME,
                          stencil_plain_state(), -2, 0);
    if !floor return false;
    ogpu.set_position(*floor.transform, .{ 0, -1, 0 });
    ogpu.set_scale(*floor.transform, .{ 2, t * 0.5, 2 });
    if !ogpu.set_parent(*floor.transform, *demo.cube) return false;

    return true;
}

// One outward-facing size-2 quad per side; only camera-facing windows write.
stencil_build_windows :: (demo: *Stencil_Demo) -> bool {
    for index: 0..3 {
        angle := cast(float) index * PI / 2.0;
        window := stencil_mesh(demo, "stencil-window", *demo.quad, STENCIL_MATERIAL_WINDOW,
                               stencil_mask_state(), -1, cast(u32) (index + 1));
        if !window return false;
        ogpu.set_rotation(*window.transform, 0, angle, 0);
        ogpu.set_position(*window.transform, .{ sin(angle), 0, cos(angle) });
        if !ogpu.set_parent(*window.transform, *demo.cube) return false;
        demo.windows[index] = window;
    }
    return true;
}

stencil_build_worlds :: (demo: *Stencil_Demo) -> bool {
    for index: 0..3 {
        world := *demo.worlds[index];
        ogpu.init_transform(*world.pivot);
        if !ogpu.set_parent(*world.pivot, *demo.cube) return false;

        ref := cast(u32) (index + 1);
        room := stencil_mesh(demo, "stencil-room", *demo.room_box,
                             STENCIL_MATERIAL_ROOM + index,
                             stencil_inside_room_state(), 0, ref);
        if !room return false;
        if !ogpu.set_parent(*room.transform, *demo.cube) return false;
        world.room = room;
        world.parts[0] = room;
        world.part_count = 1;

        object_geometry := *demo.small_box;
        offsets: [4] ogpu.Vec3;
        offset_count: s64 = 1;
        if index == 0 object_geometry = *demo.torus_geometry;
        if index == 1 {
            object_geometry = *demo.sphere_geometry;
            offsets = .[ogpu.Vec3.{ 0.35, 0, 0 }, ogpu.Vec3.{ -0.35, 0, 0 },
                         ogpu.Vec3.{ 0, 0.35, 0 }, ogpu.Vec3.{ 0, -0.35, 0 }];
            offset_count = 4;
        }
        if index == 2 object_geometry = *demo.cone_geometry;

        for offset_index: 0..offset_count - 1 {
            part := stencil_mesh(demo, "stencil-world", object_geometry,
                                 STENCIL_MATERIAL_OBJECT + index,
                                 stencil_inside_state(), 0, ref);
            if !part return false;
            ogpu.set_position(*part.transform, offsets[offset_index]);
            if !ogpu.set_parent(*part.transform, *world.pivot) return false;
            world.parts[world.part_count] = part;
            world.part_count += 1;
        }
    }
    return true;
}
