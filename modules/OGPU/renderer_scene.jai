// One-pass scene rendering on top of the renderer: update matrices, build the opaque queue, prepare
// pipelines and per-draw offsets, then encode every draw into one pass with one submission.
//
// A caller may supply a pre-render callback. It runs on the frame's encoder after the scene is
// prepared and before the render pass begins, so a compute pass (picking) can finish and make its
// writes visible to the vertex stage in the same submission. A failed callback discards the frame
// without submitting or presenting.
//
// A caller may also supply a post-render callback. It runs on the same encoder after the scene
// pass has ended (the pass is finished, its color view still borrowed by the caller) and before
// the encoder is finished, so an overlay pass (for example a MicroUI pane loaded over the
// scene) can encode into the one submission. It shares the pre-render callback's userdata. A
// failed callback discards the frame without submitting or presenting.

Pre_Render_Callback :: #type (encoder: WGPUCommandEncoder, userdata: *void) -> bool;
Post_Render_Callback :: #type (encoder: WGPUCommandEncoder, color_view: WGPUTextureView, width, height: s32, userdata: *void) -> bool;

// Refreshes the cameras/scene, prepares the queue and uploads uniforms. Returns the pass camera slot.
renderer_prepare_scene :: (renderer: *Renderer, scene: *Transform, camera: *Camera,
                           width, height: s32, pass_info: Render_Pass_Info,
                           frustum_cull := true) -> camera_offset: u64, success: bool {
    if !renderer.alive || !gpu_context_live(*renderer.gpu) return 0, false;

    if camera {
        update_matrix_world(*camera.transform, false);
        if frustum_cull update_frustum(camera);
    }

    update_matrix_world(scene, false);
    build_render_queue(*renderer.queue, scene, camera, frustum_cull);

    write_time(*renderer.per_draw, renderer.time, renderer.delta_time);

    camera_offset, camera_ok := write_camera(*renderer.per_draw, camera, width, height);

    if !camera_ok return 0, false;

    array_resize(*renderer.prepared, 0);

    for mesh: renderer.queue {
        if !mesh.alive || !mesh.shader || !mesh.shader.alive || !mesh.geometry || !mesh.geometry.alive
            continue;

        if mesh.bind_groups[0].native_group && mesh.bind_groups[0].device != renderer.gpu.device {
            log_error("OGPU: mesh '%' has a group(0) from another device", mesh.label);
            continue;
        }

        if mesh.bind_groups[2].native_group && mesh.bind_groups[2].device != renderer.gpu.device {
            log_error("OGPU: mesh '%' has a group(2) from another device", mesh.label);
            continue;
        }

        if mesh.indirect.buffer {
            if mesh.indirect.device != renderer.gpu.device ||
               !(mesh.indirect.usage & .Indirect) ||
               mesh.indirect_offset % 4 != 0 ||
               mesh.indirect_offset > mesh.indirect.byte_size ||
               mesh.indirect.byte_size - mesh.indirect_offset < 16 {
                log_error("OGPU: mesh '%' has an invalid indirect draw", mesh.label);
                continue;
            }
        }

        pipeline := get_pipeline(*renderer.pipelines, mesh, pass_info);

        if !pipeline continue;

        object_offset: u64;

        if mesh.shader.uses_engine_object {
            object_ok: bool;
            object_offset, object_ok = write_object(*renderer.per_draw, *mesh.per_draw_slot,
                                                     mesh.world_matrix, mesh.world_version,
                                                     mesh.shader.needs);

            if !object_ok continue;
        }

        array_add(*renderer.prepared, Prepared_Draw.{
            mesh = mesh,
            pipeline = pipeline,
            object_offset = object_offset,
        });
    }

    // Object writes may have grown the buffer; rebuild the engine groups before encoding.
    return camera_offset, update_engine_bind_groups(*renderer.engine_groups,
                                                     *renderer.engine_layouts,
                                                     *renderer.per_draw);
}

// Encodes one colour+depth pass with the prepared draws and binds the engine groups once per pass.
renderer_encode_scene_pass :: (renderer: *Renderer, encoder: WGPUCommandEncoder,
                               color_view, depth_view: WGPUTextureView,
                               width, height: s32, camera_offset: u64) -> bool {
    color: WGPURenderPassColorAttachment;
    color.view = color_view;
    color.loadOp = .Clear;
    color.storeOp = .Store;
    color.clearValue = renderer.clear_color;

    depth: WGPURenderPassDepthStencilAttachment;

    pass_desc: WGPURenderPassDescriptor;
    pass_desc.colorAttachmentCount = 1;
    pass_desc.colorAttachments = *color;

    if renderer_depth_attachment(renderer, depth_view, *depth) {
        pass_desc.depthStencilAttachment = *depth;
    }

    pass := wgpuCommandEncoderBeginRenderPass(encoder, *pass_desc);

    if !pass {
        log_error("OGPU: could not begin the scene pass");
        return false;
    }

    wgpuRenderPassEncoderSetBindGroup(pass, TIME_GROUP, renderer.engine_groups.time, 0, null);

    last_pipeline: WGPURenderPipeline;
    last_geometry: *Geometry;
    last_index_buffer: WGPUBuffer;
    last_index_format: WGPUIndexFormat;
    group0_bound: WGPUBindGroup;
    group2_bound: WGPUBindGroup;
    group0_set: bool;
    group2_set: bool;
    geometry_set: bool;
    index_set: bool;
    bound_stencil_ref: u32;
    pass_has_stencil := depth_view && texture_format_has_stencil(renderer.depth_format);

    for draw: renderer.prepared {
        mesh := draw.mesh;

        if draw.pipeline != last_pipeline {
            wgpuRenderPassEncoderSetPipeline(pass, draw.pipeline);
            renderer.pipeline_sets += 1;
            last_pipeline = draw.pipeline;
            // Conservative: a pipeline switch forgets the pass-local binding and stream reuse.
            group0_set = false;
            group2_set = false;
            geometry_set = false;
            index_set = false;
        }

        // A pass starts at reference 0; stencil meshes re-aim it per draw so
        // one cached pipeline serves every reference value.
        if pass_has_stencil && mesh_state_has_stencil(mesh.state) &&
           mesh.stencil_ref != bound_stencil_ref {
            wgpuRenderPassEncoderSetStencilReference(pass, mesh.stencil_ref);
            bound_stencil_ref = mesh.stencil_ref;
        }

        group0 := renderer.engine_layouts.empty_group;
        group2 := renderer.engine_layouts.empty_group;
        if mesh.bind_groups[0].native_group group0 = mesh.bind_groups[0].native_group;
        if mesh.bind_groups[2].native_group group2 = mesh.bind_groups[2].native_group;

        if !group0_set || group0 != group0_bound {
            wgpuRenderPassEncoderSetBindGroup(pass, 0, group0, 0, null);
            renderer.bind_group_sets += 1;
            group0_bound = group0;
            group0_set = true;
        }

        if !group2_set || group2 != group2_bound {
            wgpuRenderPassEncoderSetBindGroup(pass, 2, group2, 0, null);
            renderer.bind_group_sets += 1;
            group2_bound = group2;
            group2_set = true;
        }

        offsets: [2] u32 = .[cast(u32) camera_offset, cast(u32) draw.object_offset];
        wgpuRenderPassEncoderSetBindGroup(pass, ENGINE_GROUP, renderer.engine_groups.engine, 2,
                                         offsets.data);

        geometry := mesh.geometry;

        if !geometry_set || geometry != last_geometry {
            for buffer, index: geometry.buffers {
                wgpuRenderPassEncoderSetVertexBuffer(pass, cast(u32) index, buffer, 0,
                                                     WGPU_WHOLE_SIZE);
                renderer.vertex_buffer_sets += 1;
            }
            last_geometry = geometry;
            geometry_set = true;
            index_set = false;
        }

        if mesh.indirect.buffer {
            wgpuRenderPassEncoderDrawIndirect(pass, mesh.indirect.buffer,
                                              mesh.indirect_offset);
            renderer.indirect_draws += 1;
            renderer.draws += 1;
            continue;
        }

        if geometry.index_buffer {
            if !index_set || geometry.index_buffer != last_index_buffer ||
               geometry.index_format != last_index_format {
                wgpuRenderPassEncoderSetIndexBuffer(pass, geometry.index_buffer,
                                                    geometry.index_format, 0, WGPU_WHOLE_SIZE);
                renderer.index_buffer_sets += 1;
                last_index_buffer = geometry.index_buffer;
                last_index_format = geometry.index_format;
                index_set = true;
            }
            wgpuRenderPassEncoderDrawIndexed(pass, geometry.index_count,
                                             geometry.instance_count, 0, 0, 0);
            renderer.indexed_draws += 1;
        } else {
            wgpuRenderPassEncoderDraw(pass, geometry.vertex_count,
                                      geometry.instance_count, 0, 0);
            renderer.vertex_draws += 1;
        }

        renderer.draws += 1;
    }

    wgpuRenderPassEncoderEnd(pass);
    wgpuRenderPassEncoderRelease(pass);
    renderer.passes += 1;

    return true;
}

// Renders a scene into an offscreen colour target. This is a complete frame: it resets camera slots,
// opens one pass, submits once and does not present.
renderer_render_scene :: (renderer: *Renderer, scene: *Transform, camera: *Camera,
                          target: *Offscreen_Target, pre_render: Pre_Render_Callback = null,
                          userdata: *void = null, frustum_cull := true,
                          post_render: Post_Render_Callback = null) -> Render_Status {
    if renderer.device_lost return .DEVICE_LOST;
    if !renderer.alive || !gpu_context_live(*renderer.gpu) return .FAILED;
    if !target || !target.view return .FAILED;

    if target.width <= 0 || target.height <= 0 {
        renderer.gpu.width = target.width;
        renderer.gpu.height = target.height;
        return .SUSPENDED;
    }

    if !renderer_ensure_depth(renderer, target.width, target.height) return .FAILED;

    pass_info := Render_Pass_Info.{
        color_format = target.format,
        depth_format = ifx renderer.depth_enabled then renderer.depth_format else WGPUTextureFormat.Undefined,
    };

    encoder := wgpuDeviceCreateCommandEncoder(renderer.gpu.device, null);

    if !encoder {
        log_error("OGPU: could not create the scene encoder");
        return .FAILED;
    }

    defer wgpuCommandEncoderRelease(encoder);

    if !renderer_record_scene(renderer, encoder, target.view, renderer.depth_view, target.width,
                              target.height, scene, camera, pass_info, pre_render, userdata,
                              frustum_cull, post_render) {
        return .FAILED;
    }

    commands := wgpuCommandEncoderFinish(encoder, null);

    if !commands {
        log_error("OGPU: could not finish the scene encoder");
        return .FAILED;
    }

    wgpuQueueSubmit(renderer.gpu.queue, 1, *commands);
    wgpuCommandBufferRelease(commands);
    renderer.submits += 1;
    renderer.gpu.width = target.width;
    renderer.gpu.height = target.height;
    renderer.gpu.format = target.format;

    return .DRAWN;
}

// One surface frame: refresh/acquire, render the scene in one pass, submit once and present once.
renderer_frame :: (renderer: *Renderer, scene: *Transform, camera: *Camera,
                   pre_render: Pre_Render_Callback = null, userdata: *void = null,
                   frustum_cull := true, post_render: Post_Render_Callback = null) -> Render_Status {
    if renderer.device_lost return .DEVICE_LOST;
    if !renderer.alive || !gpu_context_live(*renderer.gpu) return .FAILED;
    if !renderer.has_surface return .FAILED;

    status := renderer_refresh(renderer);
    if status != .DRAWN return status;
    width := renderer.gpu.width;
    height := renderer.gpu.height;

    texture, action, suboptimal := surface_acquire(*renderer.surface);

    if action == .SKIP || action == .RECONFIGURE return .SUSPENDED;
    if action != .DRAW || !texture return .FAILED;

    defer wgpuTextureRelease(texture);

    view := wgpuTextureCreateView(texture, null);

    if !view {
        log_error("OGPU: could not create a view of the acquired surface texture");
        return .FAILED;
    }

    defer wgpuTextureViewRelease(view);

    pass_info := Render_Pass_Info.{
        color_format = renderer.gpu.format,
        depth_format = ifx renderer.depth_enabled then renderer.depth_format else WGPUTextureFormat.Undefined,
    };

    encoder := wgpuDeviceCreateCommandEncoder(renderer.gpu.device, null);

    if !encoder {
        log_error("OGPU: could not create the scene encoder");
        return .FAILED;
    }

    defer wgpuCommandEncoderRelease(encoder);

    if !renderer_record_scene(renderer, encoder, view, renderer.depth_view, width, height, scene,
                              camera, pass_info, pre_render, userdata, frustum_cull,
                              post_render) {
        return .FAILED;
    }

    commands := wgpuCommandEncoderFinish(encoder, null);

    if !commands {
        log_error("OGPU: could not finish the scene encoder");
        return .FAILED;
    }

    wgpuQueueSubmit(renderer.gpu.queue, 1, *commands);
    wgpuCommandBufferRelease(commands);
    renderer.submits += 1;

    if !surface_present(*renderer.surface) return .FAILED;

    renderer.presents += 1;
    if suboptimal renderer.surface.needs_reconfigure = true;

    return .DRAWN;
}

#scope_file

// Shared frame recording for surface and offscreen targets: reset camera slots, prepare the scene
// and its uniforms, run the optional pre-render callback, encode the pass, flush pending writes,
// then run the optional post-render callback on the still-open encoder.
renderer_record_scene :: (renderer: *Renderer, encoder: WGPUCommandEncoder,
                          color_view, depth_view: WGPUTextureView, width, height: s32,
                          scene: *Transform, camera: *Camera, pass_info: Render_Pass_Info,
                          pre_render: Pre_Render_Callback, userdata: *void,
                          frustum_cull := true, post_render: Post_Render_Callback = null) -> bool {
    reset(*renderer.per_draw);

    camera_offset, prepared := renderer_prepare_scene(renderer, scene, camera, width, height,
                                                      pass_info, frustum_cull);

    if !prepared return false;

    if pre_render {
        if !pre_render(encoder, userdata) {
            log_error("OGPU: the pre-render callback failed");
            return false;
        }
    }

    if !renderer_encode_scene_pass(renderer, encoder, color_view, depth_view, width, height,
                                   camera_offset) return false;

    flush(*renderer.per_draw);

    if post_render {
        if !post_render(encoder, color_view, width, height, userdata) {
            log_error("OGPU: the post-render callback failed");
            return false;
        }
    }

    return true;
}
