// Triangle example. Build natively with:
//   jaic -import_dir modules examples/triangle/main.jai -exe triangle
// The browser build uses the same entry point through Jacket's web target:
//   jacket build --target web examples/triangle/main.jai
#import "Basic";
#if OS != .WASM {
    support :: #import "Example_Support";
    #import "Input";
}
#import "Extensions/WebGPU";
#load "triangle.jai";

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
                    print("usage: triangle [--frames N] [--trace]\n");
                } else {
                    print("usage: triangle [--frames N]\n");
                }
                exit(2);
            }
        }

        if !run_window(frame_limit, trace) exit(1);
    }
}

#if OS != .WASM {
run_window :: (frame_limit: s32, trace := false) -> bool {
    app, opened := support.open_window("TypeGPU triangle");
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
    });

    if !canvas_ok return false;

    triangle, triangle_ok := create_triangle_checked(app.instance, app.device, *root, tgpu.contextFormat(*canvas));

    if !triangle_ok return false;

    print("triangle: % x %, surface format %, present mode %, alpha mode %\n",
          tgpu.contextWidth(*canvas), tgpu.contextHeight(*canvas), tgpu.contextFormat(*canvas),
          tgpu.contextPresentMode(*canvas), tgpu.contextAlphaMode(*canvas));

    frames := 0;

    while frame_limit == 0 || frames < frame_limit {
        support.poll_events();

        quit := false;

        for events_this_frame {
            if it.type == .QUIT quit = true;
            if it.type == .KEYBOARD && it.key_pressed && it.key_code == .ESCAPE quit = true;
        }

        if quit break;

        width, height, size_status := tgpu.contextRefreshSize(*canvas, *root);

        if size_status == .SUSPENDED {
            sleep_milliseconds(16);
            continue;
        }

        if size_status == .FAILED return false;

        if size_status == .REBUILD_REQUIRED {
            log_error("triangle: the canvas format changed; rebuild the pipeline for %", tgpu.contextFormat(*canvas));
            return false;
        }

        outcome := render_triangle_frame(*root, *triangle, *canvas, width, height);

        // Drain callbacks such as uncaptured validation errors on every iteration.
        wgpuInstanceProcessEvents(app.instance);

        if outcome == .Failed return false;

        if outcome == .Skipped {
            sleep_milliseconds(1);
            continue;
        }

        frames += 1;
    }

    print("triangle: drew % frames\n", frames);

    #if tgpu.LEDGER_DEBUG {
        if trace {
            tgpu.destroy(*root);

            kinds := tgpu.rootTrace(*root);

            print("triangle trace: % records\n", kinds.count);

            for kind: kinds print("  %\n", kind);
        }
    }

    return true;
}
}

#if OS == .WASM {
run_browser :: () -> bool {
    if !webgpu_available() {
        log_error("triangle: this browser does not provide WebGPU");
        return false;
    }

    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("triangle: could not create a WebGPU instance");
        return false;
    }
    defer wgpuInstanceRelease(instance);

    surface := wgpuInstanceCreateSurface(instance, null);
    if !surface {
        log_error("triangle: the browser page did not provide a canvas surface");
        return false;
    }
    defer wgpuSurfaceRelease(surface);

    adapter_options: WGPURequestAdapterOptions;
    adapter_options.compatibleSurface = surface;
    adapter := webgpu_request_adapter(instance, *adapter_options);
    if !adapter return false;
    defer wgpuAdapterRelease(adapter);

    device := webgpu_request_device(instance, adapter);
    if !device return false;
    defer wgpuDeviceRelease(device);

    root, root_ok := tgpu.initFromDevice(device);
    if !root_ok return false;
    defer tgpu.destroy(*root);

    canvas, canvas_ok := tgpu.configureContext(*root, .{
        window = null,
        surface = surface,
        adapter = adapter,
    });
    if !canvas_ok return false;
    defer tgpu.release(*canvas);

    triangle, triangle_ok := create_triangle_checked(instance, device, *root, tgpu.contextFormat(*canvas));
    if !triangle_ok return false;

    print("triangle: % x %, surface format %, present mode %, alpha mode %\n",
          tgpu.contextWidth(*canvas), tgpu.contextHeight(*canvas), tgpu.contextFormat(*canvas),
          tgpu.contextPresentMode(*canvas), tgpu.contextAlphaMode(*canvas));

    frames := 0;

    while true {
        width, height, size_status := tgpu.contextRefreshSize(*canvas, *root);

        if size_status == .SUSPENDED {
            webgpu_present(surface);
            continue;
        }

        if size_status == .FAILED return false;

        if size_status == .REBUILD_REQUIRED {
            log_error("triangle: the canvas format changed; rebuild the pipeline for %", tgpu.contextFormat(*canvas));
            return false;
        }

        outcome := render_triangle_frame(*root, *triangle, *canvas, width, height);

        // Drain callbacks such as uncaptured validation errors on every iteration.
        wgpuInstanceProcessEvents(instance);

        if outcome == .Failed return false;

        if outcome == .Skipped {
            webgpu_present(surface);
            continue;
        }

        frames += 1;
    }

    return true;
}
}

// The one-call frame used by the window loop: refresh the aspect for the drawable size, select the
// canvas context as the color attachment, and draw three vertices.

