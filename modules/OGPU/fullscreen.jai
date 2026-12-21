// Standalone fullscreen pipelines and blits (the upstream RenderPipeline +
// blit surface), for passes that draw the shared fullscreen triangle into a
// caller-owned target instead of going through a Mesh. No engine block: the
// WGSL compiles as loaded, group 0 is the only user group, and the pipeline
// has no depth-stencil state. Intentionally narrow — it covers the options
// the stencil-buffer view exercises.

Fullscreen_Options :: struct {
    label := "ogpu fullscreen";
    code: string;
    color_format: WGPUTextureFormat = .Undefined;
}

Fullscreen_Pipeline :: struct {
    device: WGPUDevice;
    pipeline: WGPURenderPipeline;
    pipeline_layout: WGPUPipelineLayout;
    module: WGPUShaderModule;
    layout: *Bind_Group_Layout;
    reflection: tgpu.WGSL_Reflection;
    declared: [..] tgpu.WGSL_Declared_Binding;
    bindings: [..] Shader_User_Binding;
    geometry: Geometry;
    label: string;
    alive: bool;
}

// The shared fullscreen covering triangle: clip-space corners (-1,3),
// (3,-1), (-1,-1) at location 0 (vec3) with UVs 0..2 at location 1 (vec2),
// non-indexed. Pair with cull mode None.
create_fullscreen_triangle :: (gpu: *GPU_Context) -> geometry: Geometry, success: bool {
    positions := float.[-1, 3, 0, 3, -1, 0, -1, -1, 0];
    uvs := float.[0, 2, 2, 0, 0, 0];

    return create_geometry(gpu, .[
        .{ location = 0, format = .Float32x3, components = 3, data = float_bytes(positions) },
        .{ location = 1, format = .Float32x2, components = 2, data = float_bytes(uvs) },
    ]);
}

create_fullscreen_pipeline :: (pipeline: *Fullscreen_Pipeline, gpu: *GPU_Context,
                               cache: *Layout_Cache,
                               options: Fullscreen_Options) -> bool {
    if !pipeline || !gpu_context_live(gpu) return false;
    if pipeline.alive {
        log_error("OGPU: fullscreen pipeline '%' is already initialized", pipeline.label);
        return false;
    }
    if !cache || cache.device != gpu.device {
        log_error("OGPU: the fullscreen pipeline '%' needs the renderer's layout cache", options.label);
        return false;
    }
    if options.code.count == 0 {
        log_error("OGPU: the fullscreen pipeline '%' has no shader code", options.label);
        return false;
    }
    if options.color_format == .Undefined {
        log_error("OGPU: the fullscreen pipeline '%' needs a colour target format", options.label);
        return false;
    }

    pipeline.* = .{};
    pipeline.device = gpu.device;
    pipeline.label = copy_string(options.label);

    reflection, parsed := tgpu.reflectWGSL(options.code);
    if !parsed {
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }
    pipeline.reflection = reflection;

    if !tgpu.selectWGSLInterfaces(*pipeline.reflection, "vs", "fs", allow_storage = true) {
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }

    pipeline.declared = tgpu.wgslDeclaredBindings(*pipeline.reflection);

    entries: [..] Bind_Group_Entry;
    defer array_free(entries);

    for binding_index: 0..pipeline.reflection.binding_count - 1 {
        binding := pipeline.reflection.bindings[binding_index];
        if binding.group != 0 {
            log_error("OGPU: the fullscreen pipeline '%' binds group %, but only group(0) is supported",
                      options.label, binding.group);
            destroy_fullscreen_pipeline(pipeline);
            return false;
        }
        user := shader_user_binding(binding);
        array_add(*pipeline.bindings, user);
        array_add(*entries, Bind_Group_Entry.{
            binding = user.binding,
            visibility = user.visibility,
            min_size = user.min_size,
            buffer_kind = user.buffer_kind,
            resource_kind = user.resource_kind,
            texture_sample_type = user.texture_sample_type,
        });
    }

    if entries.count > 0 {
        interned: bool;
        pipeline.layout, interned = intern_bind_group_layout(cache, 0, entries);
        if !interned {
            destroy_fullscreen_pipeline(pipeline);
            return false;
        }
    }

    geometry_ok: bool;
    pipeline.geometry, geometry_ok = create_fullscreen_triangle(gpu);
    if !geometry_ok {
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }

    for index: 0..pipeline.reflection.vertex_input_count - 1 {
        input := pipeline.reflection.vertex_inputs[index];
        format, found := geometry_attribute_format(*pipeline.geometry, input.location);
        if !found || format != input.format {
            log_error("OGPU: the fullscreen pipeline '%' needs vertex location % as %, which the fullscreen triangle lacks",
                      options.label, input.location, input.format);
            destroy_fullscreen_pipeline(pipeline);
            return false;
        }
    }

    pipeline.pipeline_layout = fullscreen_pipeline_layout(pipeline);
    if !pipeline.pipeline_layout {
        log_error("OGPU: the device could not create the pipeline layout for '%'", options.label);
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }

    wgsl: WGPUShaderSourceWGSL;
    wgsl.code = to_string_view(options.code);

    module_desc: WGPUShaderModuleDescriptor;
    module_desc.label = to_string_view(pipeline.label);
    module_desc.nextInChain = *wgsl.chain;

    pipeline.module = wgpuDeviceCreateShaderModule(gpu.device, *module_desc);
    if !pipeline.module {
        log_error("OGPU: the device could not create the fullscreen shader module for '%'", options.label);
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }

    pipeline.pipeline = create_fullscreen_native_pipeline(pipeline, options.color_format);
    if !pipeline.pipeline {
        destroy_fullscreen_pipeline(pipeline);
        return false;
    }

    pipeline.alive = true;
    return true;
}

// Releases the pipeline, layout, module and owned reflection/geometry.
// Repeated destruction is safe.
destroy_fullscreen_pipeline :: (pipeline: *Fullscreen_Pipeline) {
    if !pipeline return;

    if pipeline.pipeline wgpuRenderPipelineRelease(pipeline.pipeline);
    if pipeline.pipeline_layout wgpuPipelineLayoutRelease(pipeline.pipeline_layout);
    if pipeline.module wgpuShaderModuleRelease(pipeline.module);
    destroy_geometry(*pipeline.geometry);
    tgpu.release(*pipeline.reflection);
    array_free(pipeline.declared);
    array_free(pipeline.bindings);
    if pipeline.label.count free(pipeline.label);

    pipeline.* = .{};
}

// Creates the group(0) bind group from a named resource record, like
// create_bind_group for mesh shaders.
fullscreen_create_bind_group :: (pipeline: *Fullscreen_Pipeline, resources: $R)
    -> bind_group: Bind_Group, success: bool {
    if !pipeline.alive || !pipeline.layout {
        log_error("OGPU: the fullscreen pipeline '%' has no group(0) layout", pipeline.label);
        return .{}, false;
    }
    return named_create_bind_group(pipeline.device, 0, pipeline.declared, pipeline.bindings,
                                   pipeline.layout, resources);
}

// Opens a colour-only pass on `encoder` (clearing to transparent black —
// the fullscreen triangle covers every pixel, so the clear is inert),
// draws the triangle through `group`, and ends the pass. The caller owns
// finishing and submitting the encoder.
fullscreen_blit :: (pipeline: *Fullscreen_Pipeline, encoder: WGPUCommandEncoder,
                    target_view: WGPUTextureView, group: *Bind_Group) -> bool {
    if !pipeline.alive || !encoder || !target_view || !group || !group.native_group {
        log_error("OGPU: fullscreen_blit needs a live pipeline, encoder, target view and bind group");
        return false;
    }

    color: WGPURenderPassColorAttachment;
    color.view = target_view;
    color.loadOp = .Clear;
    color.storeOp = .Store;
    color.clearValue = .{};

    pass_desc: WGPURenderPassDescriptor;
    pass_desc.colorAttachmentCount = 1;
    pass_desc.colorAttachments = *color;

    pass := wgpuCommandEncoderBeginRenderPass(encoder, *pass_desc);
    if !pass {
        log_error("OGPU: could not begin the fullscreen blit pass");
        return false;
    }
    defer wgpuRenderPassEncoderRelease(pass);

    wgpuRenderPassEncoderSetPipeline(pass, pipeline.pipeline);
    wgpuRenderPassEncoderSetBindGroup(pass, 0, group.native_group, 0, null);
    for buffer, index: pipeline.geometry.buffers {
        wgpuRenderPassEncoderSetVertexBuffer(pass, cast(u32) index, buffer, 0, WGPU_WHOLE_SIZE);
    }
    wgpuRenderPassEncoderDraw(pass, pipeline.geometry.vertex_count, 1, 0, 0);
    wgpuRenderPassEncoderEnd(pass);
    return true;
}

#scope_module

fullscreen_pipeline_layout :: (pipeline: *Fullscreen_Pipeline) -> WGPUPipelineLayout {
    desc: WGPUPipelineLayoutDescriptor;
    desc.label = to_string_view(pipeline.label);

    layouts: [1] WGPUBindGroupLayout;
    if pipeline.layout {
        layouts[0] = pipeline.layout.native_layout;
        desc.bindGroupLayoutCount = 1;
        desc.bindGroupLayouts = layouts.data;
    }

    return wgpuDeviceCreatePipelineLayout(pipeline.device, *desc);
}

create_fullscreen_native_pipeline :: (pipeline: *Fullscreen_Pipeline,
                                      color_format: WGPUTextureFormat) -> WGPURenderPipeline {
    attributes: [..][..] WGPUVertexAttribute;
    streams := native_vertex_streams(*pipeline.geometry, *attributes);
    defer {
        for attribute_array: attributes array_free(attribute_array);
        array_free(attributes);
        array_free(streams);
    }

    target: WGPUColorTargetState;
    target.format = color_format;
    target.writeMask = .All;

    fragment: WGPUFragmentState;
    fragment.module = pipeline.module;
    fragment.entryPoint = to_string_view("fs");
    fragment.targetCount = 1;
    fragment.targets = *target;

    desc: WGPURenderPipelineDescriptor;
    desc.label = to_string_view(pipeline.label);
    desc.layout = pipeline.pipeline_layout;
    desc.vertex.module = pipeline.module;
    desc.vertex.entryPoint = to_string_view("vs");
    desc.vertex.bufferCount = cast(u64) streams.count;
    desc.vertex.buffers = streams.data;
    desc.fragment = *fragment;
    desc.primitive.topology = .TriangleList;
    desc.primitive.frontFace = .CCW;
    desc.primitive.cullMode = .None;
    desc.multisample.count = 1;
    desc.multisample.mask = 0xFFFF_FFFF;

    native := wgpuDeviceCreateRenderPipeline(pipeline.device, *desc);
    if !native log_error("OGPU: the device could not create the fullscreen pipeline '%'", pipeline.label);
    return native;
}
