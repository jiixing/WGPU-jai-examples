// Windowed phong reflection on the loaded teapot. Build natively with:
//   jaic -import_dir modules examples/phong-reflection/main.jai -exe phong
// The browser build uses the same entry point through Jacket's web target:
//   jacket build --target web
//
// The OBJ is read from `assets/phong/teapot.obj` beside the executable or page. Left drag orbits,
// Shift + left or middle drag translates the camera, the wheel zooms, Escape or closing the window
// quits.
#import "Basic";
support :: #import "Example_Support";
#import "Input";
#import "Window_Creation";
#import "Extensions/WebGPU";
tgpu :: #import "T_WGPU";
#load "phong.jai";
#load "input.jai";

main :: () {
    #if OS == .WASM {
        if !run_browser() exit(1);
    } else {
        args := get_command_line_arguments();
        frame_limit: s32;
        trace := false;

        index := 1;

        while index < args.count {
            arg := args[index];

            if arg == "--frames" && index + 1 < args.count {
                frame_limit = cast(s32) string_to_int(args[index + 1]);
                index += 2;
            } else if tgpu.LEDGER_DEBUG && arg == "--trace" {
                trace = true;
                index += 1;
            } else {
                #if tgpu.LEDGER_DEBUG {
                    print("usage: phong [--frames N] [--trace]\n");
                } else {
                    print("usage: phong [--frames N]\n");
                }
                exit(2);
            }
        }

        if !run_window(frame_limit, trace) exit(1);
    }
}

Phong_Runtime :: struct {
    scene: Phong_Scene;
    depth: Phong_Depth;
    camera_dirty := true;
    native_drag: Phong_Drag;
    camera_drag: Phong_Drag;
    pointer_events: [..] Phong_Pointer_Event;
    frames: s32;
}

Phong_Frame_Result :: enum {
    DRAWN;
    SUSPENDED;
    SKIPPED;
    REBUILD;
    QUIT;
    FAILED;
}

phong_runtime_init :: (root: *tgpu.Root, canvas: *tgpu.Canvas_Context, runtime: *Phong_Runtime) -> bool {
    format := tgpu.contextFormat(canvas);
    scene, scene_ok := create_phong_scene(root, format);

    if !scene_ok return false;

    runtime.scene = scene;

    initial_width := tgpu.contextWidth(canvas);
    initial_height := tgpu.contextHeight(canvas);

    if initial_width > 0 && initial_height > 0 {
        if !recreate_phong_depth(root, *runtime.depth, initial_width, initial_height) return false;
    }

    pipeline, pipeline_ok := create_phong_pipeline(root, *runtime.scene);

    if !pipeline_ok return false;

    if !use_phong_pipeline(*runtime.scene, pipeline) return false;

    runtime.native_drag = .{ allowed_buttons = support.POINTER_LEFT | support.POINTER_MIDDLE };
    runtime.camera_dirty = true;

    print("phong: % x %, surface format %, present mode %, alpha mode %\n",
          tgpu.contextWidth(canvas), tgpu.contextHeight(canvas), tgpu.contextFormat(canvas),
          tgpu.contextPresentMode(canvas), tgpu.contextAlphaMode(canvas));

    return true;
}

phong_runtime_shutdown :: (runtime: *Phong_Runtime) {
    release_phong_depth(*runtime.depth);
    array_free(runtime.pointer_events);
}

// Advances one frame: input, resize and surface recovery, camera upload, then the draw. Callers
// decide how to wait or present when no frame was drawn.
phong_step_frame :: (runtime: *Phong_Runtime, root: *tgpu.Root, canvas: *tgpu.Canvas_Context,
                     instance: WGPUInstance, window: Window_Type) -> Phong_Frame_Result {
    if update_phong_window_events(window, *runtime.scene.camera_control, *runtime.native_drag,
                                  *runtime.camera_drag, *runtime.pointer_events) runtime.camera_dirty = true;

    quit := false;

    for events_this_frame {
        if it.type == .QUIT quit = true;
        if it.type == .KEYBOARD && it.key_pressed && it.key_code == .ESCAPE quit = true;

        if it.type == .MOUSE_WHEEL {
            phong_camera_zoom(*runtime.scene.camera_control, it.wheel_delta);
            runtime.camera_dirty = true;
        }
    }

    if quit return .QUIT;

    width, height, size_status := tgpu.contextRefreshSize(canvas, root);

    if size_status == .SUSPENDED return .SUSPENDED;
    if size_status == .FAILED return .FAILED;

    if size_status == .REBUILD_REQUIRED {
        // The surface format changed, so the pipeline no longer matches it. The depth format is
        // unaffected.
        tgpu.release(*runtime.scene.pipeline);
        runtime.scene.format = tgpu.contextFormat(canvas);
        pipeline, pipeline_ok := create_phong_pipeline(root, *runtime.scene);

        if !pipeline_ok return .FAILED;

        if !use_phong_pipeline(*runtime.scene, pipeline) return .FAILED;

        tgpu.contextRebuildComplete(canvas);
        runtime.camera_dirty = true;
        return .REBUILD;
    }

    if !runtime.depth.texture.root || runtime.depth.width != width || runtime.depth.height != height {
        if !recreate_phong_depth(root, *runtime.depth, width, height) return .FAILED;
        runtime.camera_dirty = true;
    }

    if runtime.camera_dirty {
        if !write_phong_camera(root, *runtime.scene, cast(float) width / cast(float) height) return .FAILED;
        runtime.camera_dirty = false;
    }

    outcome := draw_phong(*runtime.scene, *runtime.depth, canvas = canvas);

    // Drain callbacks such as uncaptured validation errors on every iteration.
    wgpuInstanceProcessEvents(instance);

    if outcome == .Failed return .FAILED;
    if outcome == .Skipped return .SKIPPED;

    runtime.frames += 1;
    return .DRAWN;
}

#if OS != .WASM {
run_window :: (frame_limit: s32, trace := false) -> bool {
    app, opened := support.open_window("TypeGPU phong reflection");
    if !opened return false;
    defer support.close_window(*app);

    root, root_ok := tgpu.initFromDevice(app.device);

    if !root_ok return false;

    #if tgpu.LEDGER_DEBUG {
        defer array_free(root.trace);
        if trace tgpu.rootEnableTrace(*root);
    }
    defer tgpu.destroy(*root);

    canvas, canvas_ok := tgpu.configureContext(*root, .{
        window = app.window,
        surface = app.surface,
        adapter = app.adapter,
        alpha_mode = .Premultiplied,
    });

    if !canvas_ok return false;
    defer tgpu.release(*canvas);

    runtime: Phong_Runtime;
    defer phong_runtime_shutdown(*runtime);

    if !phong_runtime_init(*root, *canvas, *runtime) return false;

    while frame_limit == 0 || runtime.frames < frame_limit {
        result := phong_step_frame(*runtime, *root, *canvas, app.instance, app.window);

        if result == .QUIT break;
        if result == .FAILED return false;
        if result == .SUSPENDED { sleep_milliseconds(16); continue; }
        if result == .SKIPPED { sleep_milliseconds(1); continue; }
        if result == .REBUILD continue;
    }

    print("phong: drew % frames\n", runtime.frames);

    #if tgpu.LEDGER_DEBUG {
        if trace {
            tgpu.destroy(*root);

            kinds := tgpu.rootTrace(*root);

            print("phong trace: % records\n", kinds.count);

            for kind: kinds print("  %\n", kind);
        }
    }

    return true;
}
}

#if OS == .WASM {
run_browser :: () -> bool {
    if !webgpu_available() {
        log_error("phong: this browser does not provide WebGPU");
        return false;
    }

    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("phong: could not create a WebGPU instance");
        return false;
    }
    defer wgpuInstanceRelease(instance);

    surface := wgpuInstanceCreateSurface(instance, null);
    if !surface {
        log_error("phong: the browser page did not provide a canvas surface");
        return false;
    }
    defer wgpuSurfaceRelease(surface);

    adapter_options: WGPURequestAdapterOptions;
    adapter_options.compatibleSurface = surface;
    adapter := webgpu_request_adapter(instance, *adapter_options);
    if !adapter {
        log_error("phong: no WebGPU adapter is compatible with the canvas surface");
        return false;
    }
    defer wgpuAdapterRelease(adapter);

    device := webgpu_request_device(instance, adapter);
    if !device {
        log_error("phong: could not create a WebGPU device");
        return false;
    }
    defer wgpuDeviceRelease(device);

    root, root_ok := tgpu.initFromDevice(device);
    if !root_ok return false;
    defer tgpu.destroy(*root);

    canvas, canvas_ok := tgpu.configureContext(*root, .{
        window = null,
        surface = surface,
        adapter = adapter,
        alpha_mode = .Premultiplied,
    });
    if !canvas_ok return false;
    defer tgpu.release(*canvas);

    runtime: Phong_Runtime;
    defer phong_runtime_shutdown(*runtime);

    if !phong_runtime_init(*root, *canvas, *runtime) return false;

    no_window: Window_Type;

    while true {
        result := phong_step_frame(*runtime, *root, *canvas, instance, no_window);

        if result == .QUIT break;
        if result == .FAILED return false;

        if result == .SUSPENDED || result == .SKIPPED || result == .REBUILD {
            webgpu_present(surface);
            continue;
        }
    }

    print("phong: drew % frames\n", runtime.frames);
    return true;
}
}
