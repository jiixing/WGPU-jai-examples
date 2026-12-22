// Native window, frame loop and input routing for ogpu-stencil: the OGPU
// scene renders the stencil worlds, and the MicroUI pane (plus the
// stencil-buffer debug view when selected) encodes into the same
// submission. The caller owns the WebGPU validation scope around demo
// creation (the GUI renderer contract).

#import "Basic";
#import "Input";
#import "Window_Creation";
#import "Extensions/WebGPU";
#load "stencil_scene.jai";
#load "stencil_view.jai";
#load "gui.jai";
#load "input.jai";

main :: () {
    args := get_command_line_arguments();
    defer free(args.data);

    frame_limit: s32;
    probe_gui := false;
    index := 1;
    while index < args.count {
        if args[index] == "--frames" && index + 1 < args.count {
            count, valid, remainder := string_to_int(args[index + 1]);
            if !valid || remainder.count != 0 || count < 0 || count > 0x7fff_ffff exit(2);
            frame_limit = cast(s32) count;
            index += 2;
            continue;
        }
        if args[index] == "--probe-gui" {
            probe_gui = true;
            index += 1;
            continue;
        }
        print("usage: ogpu_stencil [--frames N] [--probe-gui]\n");
        exit(2);
    }

    if !run_window(frame_limit, probe_gui) exit(1);
}

// Drives the pane through the same ordered pointer path as native input and
// checks the resulting mode at fixed frame steps: expand, choose
// "stencil buffer", then reopen and return to "scene".
Stencil_Native_Probe :: struct {
    enabled: bool;
    failed: bool;
    done: bool;
}

run_window :: (frame_limit: s32, probe_gui: bool) -> bool {
    app, opened := support.open_window("OGPU Stencil");
    if !opened return false;
    defer support.close_window(*app);

    queue := wgpuDeviceGetQueue(app.device);
    defer wgpuQueueRelease(queue);

    demo: Stencil_Demo;
    defer stencil_demo_deinit(*demo);

    width, height := webgpu_window_size(app.window);
    wgpuDevicePushErrorScope(app.device, .Validation);
    created := stencil_demo_init(*demo, .{
        device = app.device, queue = queue,
        surface = .{ window = app.window, surface = app.surface, adapter = app.adapter },
    }, width, height);
    error_type, message := webgpu_pop_error_scope(app.instance, app.device);
    if error_type != .NoError || !created {
        if error_type != .NoError log_error("ogpu-stencil: WebGPU % while creating the demo: %", error_type, message);
        return false;
    }

    input: Stencil_Input;
    defer array_free(input.events);
    clock: support.Frame_Clock;
    loss_generation := support.device_lost_generation;
    probe: Stencil_Native_Probe = .{ enabled = probe_gui };
    frames := 0;

    while frame_limit == 0 || frames < frame_limit {
        support.pointer_update_window_events(app.window, *input.native_drag, events = *input.events,
                                             ordered_wheel = true);

        quit := false;
        for events_this_frame {
            if it.type == .QUIT quit = true;
            if it.type == .KEYBOARD && it.key_pressed && it.key_code == .ESCAPE quit = true;
            if it.type == .WINDOW && it.window_event_type == .LOST_FOCUS {
                // Release any GUI press without applying a position.
                if input.owner == .GUI stencil_gui_feed_cancel(*demo);
                stencil_input_clear_gesture(*input);
            }
        }
        if quit break;

        if probe.enabled stencil_probe_advance(*demo, *input, *probe, frames);

        // Refresh before projection/pane work: suspends at zero extent,
        // reports format changes for a staged GUI rebuild.
        status := ogpu.renderer_refresh(*demo.renderer);
        if status == .DRAWN {
            width = ogpu.renderer_width(*demo.renderer);
            height = ogpu.renderer_height(*demo.renderer);
            if !stencil_demo_resize(*demo, width, height) return false;
        } else if status == .SUSPENDED {
            stencil_demo_resize(*demo, 0, 0);
        }

        _, _, client_width, client_height, client_ok := get_dimensions(app.window, false);
        valid_extent := client_ok && client_width > 0 && client_height > 0;
        for event: input.events {
            stencil_input_pointer_event(*demo, *input, event, cast(float) max(height, 1), valid_extent);
        }

        elapsed, delta := support.clock_tick(*clock);
        ogpu.renderer_set_time(*demo.renderer, elapsed, delta);

        if status == .DRAWN status = stencil_demo_update(*demo, elapsed, delta);
        wgpuInstanceProcessEvents(app.instance);

        // A loss reported by the shared callback stops the owner before another frame records.
        if support.device_lost_generation != loss_generation {
            ogpu.renderer_report_device_lost(*demo.renderer);
            return false;
        }

        if status == .FAILED || status == .DEVICE_LOST return false;
        if status == .REBUILD_REQUIRED {
            if !stencil_gui_rebuild_format(*demo.gui, app.instance, app.device,
                                            ogpu.renderer_format(*demo.renderer)) return false;
            ogpu.renderer_surface_rebuild_complete(*demo.renderer);
        }

        if status != .DRAWN {
            sleep_milliseconds(16);
            continue;
        }
        frames += 1;
    }

    if probe.enabled && !probe.done {
        log_error("ogpu-stencil: the GUI probe did not finish");
        return false;
    }
    if probe.enabled && probe.failed return false;
    if probe.enabled {
        if demo.renderer.presents != cast(u64) frames || demo.renderer.submits != cast(u64) frames {
            log_error("ogpu-stencil: probe expected one submit/present per frame (%, %, %)",
                      frames, demo.renderer.submits, demo.renderer.presents);
            return false;
        }
        print("ogpu stencil probe: % stencil blits, % GUI overlays, % submits, % presents\n",
              demo.stencil_blits, demo.overlay_passes, demo.renderer.submits,
              demo.renderer.presents);
    }

    print("ogpu stencil: drew % frames, % passes, % submits, % presents\n",
          frames, demo.renderer.passes, demo.renderer.submits, demo.renderer.presents);
    return true;
}

stencil_probe_advance :: (demo: *Stencil_Demo, input: *Stencil_Input, probe: *Stencil_Native_Probe,
                          frame: s64) {
    gui := *demo.gui;
    if frame == 3 {
        pane := gui.pane_rect;
        stencil_probe_click(input, pane.x + pane.w / 2, pane.y + 10);
    } else if frame == 6 {
        rect := gui.view_rect;
        stencil_probe_click(input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    } else if frame == 9 {
        stencil_probe_click(input, stencil_probe_popup_x(demo), stencil_gui_popup_row_y(demo, 1));
    } else if frame == 12 {
        if demo.gui.params.view != .STENCIL_BUFFER || gui.popup_valid {
            log_error("ogpu-stencil probe: the popup did not select the stencil buffer");
            probe.failed = true;
        }
    } else if frame == 15 {
        rect := gui.view_rect;
        stencil_probe_click(input, rect.x + rect.w / 2, rect.y + rect.h / 2);
    } else if frame == 18 {
        stencil_probe_click(input, stencil_probe_popup_x(demo), stencil_gui_popup_row_y(demo, 0));
    } else if frame == 21 {
        if demo.gui.params.view != .SCENE || gui.popup_valid {
            log_error("ogpu-stencil probe: the popup did not return to the scene");
            probe.failed = true;
        }
        if demo.stencil_blits <= 0 {
            log_error("ogpu-stencil probe: the stencil view never blitted");
            probe.failed = true;
        }
        probe.done = true;
    }
}

stencil_probe_click :: (input: *Stencil_Input, x, y: s32) {
    array_add(*input.events, support.Pointer_Event.{
        kind = .DOWN, source = .MOUSE, x = cast(float) x, y = cast(float) y,
        buttons = support.POINTER_LEFT,
    });
    array_add(*input.events, support.Pointer_Event.{
        kind = .UP, source = .MOUSE, x = cast(float) x, y = cast(float) y,
    });
}

stencil_probe_popup_x :: (demo: *Stencil_Demo) -> s32 {
    return demo.gui.popup_rect.x + demo.gui.popup_rect.w / 2;
}
