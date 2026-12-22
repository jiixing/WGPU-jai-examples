// Windowed scratched-steel sphere. Build with:
//   jaic -import_dir modules examples/metals/main.jai -exe .build/metals.exe
//
// The Steel material pane (top-right) edits both colors and the five material
// parameters with the pointer; Up/Down select a control, Left/Right adjust
// it, and Escape quits. Both paths route through Metals_Controls.
#import "Basic";
support :: #import "Example_Support";
#import "Input";
#import "Extensions/WebGPU";
tgpu :: #import "T_WGPU";
#load "metals.jai";
#load "gui.jai";

main :: () {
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
                print("usage: metals [--frames N] [--trace]\n");
            } else {
                print("usage: metals [--frames N]\n");
            }
            exit(2);
        }
    }

    if !run_window(frame_limit, trace) exit(1);
}

run_window :: (frame_limit: s32, trace := false) -> bool {
    app, opened := support.open_window("TypeGPU metals");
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

    scene, scene_ok := create_metals_scene_checked(app.instance, app.device, *root,
                                                    tgpu.contextFormat(*canvas));
    if !scene_ok return false;
    defer release_metals_scene(*scene);

    // The renderer borrows the root and a heap context; its creation runs in
    // the caller's validation scope like the scene setup above.
    gui: Metals_Gui;
    defer metals_gui_release(*gui);
    scene.stats.validation_scopes += 1;
    wgpuDevicePushErrorScope(app.device, .Validation);
    gui_ok := metals_gui_new(*gui, *root, tgpu.contextFormat(*canvas), *scene.controls);
    gui_error, gui_message := webgpu_pop_error_scope(app.instance, app.device);
    if gui_error != .NoError log_error("metals: WebGPU % while creating the material pane: %", gui_error, gui_message);
    if !gui_ok || gui_error != .NoError return false;

    depth: Metals_Depth;
    defer release_metals_depth(*depth);
    initial_width := tgpu.contextWidth(*canvas);
    initial_height := tgpu.contextHeight(*canvas);
    if initial_width > 0 && initial_height > 0 {
        scene.stats.validation_scopes += 1;
        wgpuDevicePushErrorScope(app.device, .Validation);
        depth_ok := recreate_metals_depth(*root, *depth, initial_width, initial_height);
        depth_error, depth_message := webgpu_pop_error_scope(app.instance, app.device);
        if !depth_ok || depth_error != .NoError {
            log_error("metals: initial depth setup failed: % %", depth_error, depth_message);
            return false;
        }
    }

    clock: support.Frame_Clock;
    frames := 0;
    elapsed_seconds: float;

    print("metals: % x %, surface format %, present mode %, alpha mode %\n",
          tgpu.contextWidth(*canvas), tgpu.contextHeight(*canvas), tgpu.contextFormat(*canvas),
          tgpu.contextPresentMode(*canvas), tgpu.contextAlphaMode(*canvas));
    drag := support.Pointer_Drag.{ allowed_buttons = support.POINTER_LEFT };
    pointer_events: [..] support.Pointer_Event;
    defer array_free(pointer_events);

    print("metals controls: pane sliders or Up/Down select, Left/Right adjust, Escape quit; selected %\n",
          metals_control_name(scene.controls.selected));

    while frame_limit == 0 || frames < frame_limit {
        support.pointer_update_window_events(app.window, *drag, events = *pointer_events,
                                              ordered_wheel = true);
        quit := false;
        lost_focus := false;

        for events_this_frame {
            if it.type == .QUIT quit = true;
            if it.type == .WINDOW && it.window_event_type == .LOST_FOCUS lost_focus = true;
            if it.type != .KEYBOARD || !it.key_pressed || it.repeat continue;

            if it.key_code == .ESCAPE quit = true;
            if it.key_code == .ARROW_UP metals_cycle_control(*scene.controls, -1);
            if it.key_code == .ARROW_DOWN metals_cycle_control(*scene.controls, 1);
            if it.key_code == .ARROW_LEFT metals_adjust_selected(*scene.controls, -1);
            if it.key_code == .ARROW_RIGHT metals_adjust_selected(*scene.controls, 1);
        }
        if quit break;

        if lost_focus metals_gui_clear_gesture(*gui, *scene.controls);
        metals_gui_apply_events(*gui, *scene.controls, pointer_events);

        width, height, size_status := tgpu.contextRefreshSize(*canvas, *root);
        if size_status == .SUSPENDED {
            metals_gui_clear_gesture(*gui, *scene.controls);
            wgpuInstanceProcessEvents(app.instance);
            sleep_milliseconds(16);
            continue;
        }
        if size_status == .FAILED return false;

        if size_status == .REBUILD_REQUIRED {
            if !metals_gui_rebuild_checked(app.instance, app.device, *root, *scene, *gui,
                                          tgpu.contextFormat(*canvas)) return false;
            tgpu.contextRebuildComplete(*canvas);
            continue;
        }

        if !depth.texture.root || depth.width != width || depth.height != height {
            scene.stats.validation_scopes += 1;
            wgpuDevicePushErrorScope(app.device, .Validation);
            depth_ok := recreate_metals_depth(*root, *depth, width, height);
            depth_error, depth_message := webgpu_pop_error_scope(app.instance, app.device);
            if !depth_ok || depth_error != .NoError {
                log_error("metals: depth resize failed: % %", depth_error, depth_message);
                return false;
            }
        }

        elapsed_seconds, _ = support.clock_tick(*clock);

        // The pane evaluates inside the frame before the Steel write, so a
        // drag or arrow edit lands in this frame's uniform. Uncaptured
        // validation errors are reported by the device callback installed at
        // the window ownership boundary; interactive frames do not pay for a
        // scope completion.
        outcome := metals_render_frame(*scene, *depth, *gui, width, height, elapsed_seconds,
                                       canvas = *canvas);
        wgpuInstanceProcessEvents(app.instance);
        if outcome == .Failed return false;
        if outcome == .Skipped {
            sleep_milliseconds(1);
            continue;
        }
        record_metals_draw(*scene, true);
        frames += 1;
    }

    print("metals: drew % frames at % seconds\n", frames, elapsed_seconds);
    print("metals stats: shader files %/parse %, scene writes %/bytes %, steel writes %/bytes %, scopes %, draws %/submits %/presents %, overlay passes %\n",
          scene.stats.shader_files_loaded, scene.stats.shader_parses,
          scene.stats.scene_writes, scene.stats.scene_write_bytes,
          scene.stats.steel_writes, scene.stats.steel_write_bytes,
          scene.stats.validation_scopes, scene.stats.draw_calls,
          scene.stats.submissions, scene.stats.presents, gui.overlay_passes);
    #if tgpu.LEDGER_DEBUG {
        if trace {
            metals_gui_release(*gui);
            tgpu.destroy(*root);
            kinds := tgpu.rootTrace(*root);
            print("metals trace: % records\n", kinds.count);
            for kind: kinds print("  %\n", kind);
        }
    }
    return true;
}
