// Native window, frame loop and input routing for ogpu-msdftext: the OGPU
// scene renders the animated MSDF text, and the MicroUI pane encodes as a
// post-render overlay in the same submission. The caller owns the WebGPU
// validation scope around demo creation (the GUI renderer contract).

#import "Basic";
#import "Input";
#import "Window_Creation";
#import "Extensions/WebGPU";
#load "font-atlas.jai";
#load "text-layout.jai";
#load "playback.jai";
#load "text-scene.jai";
#load "gui.jai";
#load "input.jai";

main :: () {
    args := get_command_line_arguments();
    defer free(args.data);

    frame_limit: s32;
    index := 1;
    while index < args.count {
        if args[index] != "--frames" || index + 1 >= args.count {
            print("usage: ogpu_msdftext [--frames N]\n");
            exit(2);
        }
        count, valid, remainder := string_to_int(args[index + 1]);
        if !valid || remainder.count != 0 || count < 0 || count > 0x7fff_ffff exit(2);
        frame_limit = cast(s32) count;
        index += 2;
    }

    if !run_window(frame_limit) exit(1);
}

run_window :: (frame_limit: s32) -> bool {
    app, opened := support.open_window("OGPU MSDFText");
    if !opened return false;
    defer support.close_window(*app);

    queue := wgpuDeviceGetQueue(app.device);
    defer wgpuQueueRelease(queue);

    demo: Msdf_Demo;
    defer msdf_demo_deinit(*demo);

    width, height := webgpu_window_size(app.window);
    wgpuDevicePushErrorScope(app.device, .Validation);
    created := msdf_demo_init(*demo, .{
        device = app.device, queue = queue,
        surface = .{ window = app.window, surface = app.surface, adapter = app.adapter },
    }, width, height);
    error_type, message := webgpu_pop_error_scope(app.instance, app.device);
    if error_type != .NoError || !created {
        if error_type != .NoError log_error("ogpu-msdftext: WebGPU % while creating the demo: %", error_type, message);
        return false;
    }

    input: Msdf_Input;
    defer array_free(input.events);
    clock: support.Frame_Clock;
    frames := 0;

    while frame_limit == 0 || frames < frame_limit {
        support.pointer_update_window_events(app.window, *input.native_drag, events = *input.events,
                                             ordered_wheel = true);

        quit := false;
        lost_focus := false;
        for events_this_frame {
            if it.type == .QUIT quit = true;
            if it.type == .KEYBOARD && it.key_pressed && it.key_code == .ESCAPE quit = true;
            if it.type == .WINDOW && it.window_event_type == .LOST_FOCUS lost_focus = true;
            msdf_input_keyboard_event(*demo, *input, it);
        }
        if quit break;

        // Refresh before projection/pane work: suspends at zero extent,
        // reports format changes for a staged GUI rebuild.
        status := ogpu.renderer_refresh(*demo.renderer);
        if status == .DRAWN {
            width = ogpu.renderer_width(*demo.renderer);
            height = ogpu.renderer_height(*demo.renderer);
            if !msdf_demo_resize(*demo, width, height) return false;
        } else if status == .SUSPENDED {
            msdf_demo_resize(*demo, 0, 0);
        }

        _, _, client_width, client_height, client_ok := get_dimensions(app.window, false);
        valid_extent := client_ok && client_width > 0 && client_height > 0;
        for event: input.events {
            msdf_input_pointer_event(*demo, *input, event, cast(float) max(height, 1), valid_extent);
        }
        msdf_input_flush_text(*demo, *input);
        if lost_focus {
            msdf_input_clear_gesture(*demo, *input);
            prior := msdf_gui_activate(*demo);
            Mu.set_focus(0);
            demo.gui.ctx.key_down = 0;
            msdf_gui_evaluate_scratch(*demo);
            context.mu_ctx = prior;
        }

        elapsed, delta := support.clock_tick(*clock);
        ogpu.renderer_set_time(*demo.renderer, elapsed, delta);

        if status == .DRAWN status = msdf_demo_update(*demo, delta);
        wgpuInstanceProcessEvents(app.instance);

        if status == .FAILED || status == .DEVICE_LOST return false;
        if status == .REBUILD_REQUIRED {
            if !msdf_gui_rebuild_format(*demo.gui, app.instance, app.device,
                                         ogpu.renderer_format(*demo.renderer)) return false;
            ogpu.renderer_surface_rebuild_complete(*demo.renderer);
        }

        if status != .DRAWN {
            sleep_milliseconds(16);
            continue;
        }
        frames += 1;
    }

    print("ogpu msdftext: drew % frames, % scene passes, % overlay passes, % submits, % presents\n",
          frames, demo.renderer.passes, demo.overlay_passes, demo.renderer.submits, demo.renderer.presents);
    return true;
}
