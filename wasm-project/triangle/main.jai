#import "Basic";
#import "Extensions/WebGPU";

SHADER :: #string WGSL
struct VertexOutput {
    @builtin(position) position: vec4f,
    @location(0) color: vec3f,
};

@group(0) @binding(0) var<uniform> aspect: f32;

@vertex
fn vs(@builtin(vertex_index) index: u32) -> VertexOutput {
    let positions = array(vec2f(0.0, 0.6), vec2f(-0.6, -0.6), vec2f(0.6, -0.6));
    let colors = array(vec3f(1.0, 0.0, 0.0), vec3f(0.0, 1.0, 0.0), vec3f(0.0, 0.0, 1.0));
    let fit = min(aspect, 1.0);
    let p = vec2f((positions[index].x / aspect) * fit, positions[index].y * fit);

    var output: VertexOutput;
    output.position = vec4f(p, 0.0, 1.0);
    output.color = colors[index];
    return output;
}

@fragment
fn fs(@location(0) color: vec3f) -> @location(0) vec4f {
    return vec4f(color, 1.0);
}
WGSL

main :: () {
    if !webgpu_available() {
        log_error("triangle: this browser does not provide WebGPU");
        exit(1);
    }

    instance := wgpuCreateInstance(null);
    if !instance {
        log_error("triangle: could not create a WebGPU instance");
        exit(1);
    }
    defer wgpuInstanceRelease(instance);

    surface := wgpuInstanceCreateSurface(instance, null);
    if !surface {
        log_error("triangle: the browser page did not provide a canvas surface");
        exit(1);
    }
    defer wgpuSurfaceRelease(surface);

    adapter_options: WGPURequestAdapterOptions;
    adapter_options.compatibleSurface = surface;
    adapter := webgpu_request_adapter(instance, *adapter_options);
    if !adapter exit(1);
    defer wgpuAdapterRelease(adapter);

    device := webgpu_request_device(instance, adapter);
    if !device exit(1);
    defer wgpuDeviceRelease(device);

    queue := wgpuDeviceGetQueue(device);
    if !queue {
        log_error("triangle: could not get the WebGPU queue");
        exit(1);
    }
    defer wgpuQueueRelease(queue);

    format := webgpu_surface_format(surface, adapter);
    if format == .Undefined {
        log_error("triangle: the browser canvas has no supported WebGPU format");
        exit(1);
    }

    width, height := webgpu_canvas_size();
    if width <= 0 || height <= 0 {
        log_error("triangle: the browser canvas has no drawable size");
        exit(1);
    }

    configure_triangle_surface(surface, device, format, width, height);

    shader := create_triangle_shader(device, SHADER);
    if !shader {
        log_error("triangle: could not create the shader module");
        exit(1);
    }
    defer wgpuShaderModuleRelease(shader);

    target: WGPUColorTargetState;
    target.format = format;
    target.writeMask = .All;

    fragment: WGPUFragmentState;
    fragment.module = shader;
    fragment.entryPoint = to_string_view("fs");
    fragment.targetCount = cast(Native_Size) 1;
    fragment.targets = *target;

    pipeline_desc: WGPURenderPipelineDescriptor;
    pipeline_desc.vertex.module = shader;
    pipeline_desc.vertex.entryPoint = to_string_view("vs");
    pipeline_desc.primitive.topology = .TriangleList;
    pipeline_desc.multisample.count = 1;
    pipeline_desc.multisample.mask = 0xFFFF_FFFF;
    pipeline_desc.fragment = *fragment;

    pipeline := wgpuDeviceCreateRenderPipeline(device, *pipeline_desc);
    if !pipeline {
        log_error("triangle: could not create the render pipeline");
        exit(1);
    }
    defer wgpuRenderPipelineRelease(pipeline);

    aspect_buffer_desc: WGPUBufferDescriptor;
    aspect_buffer_desc.size = cast(Native_Size) 16;
    aspect_buffer_desc.usage = .Uniform | .CopyDst;
    aspect_buffer := wgpuDeviceCreateBuffer(device, *aspect_buffer_desc);
    if !aspect_buffer {
        log_error("triangle: could not create the aspect uniform");
        exit(1);
    }
    defer wgpuBufferRelease(aspect_buffer);

    layout := wgpuRenderPipelineGetBindGroupLayout(pipeline, 0);
    if !layout {
        log_error("triangle: could not get the uniform bind group layout");
        exit(1);
    }
    defer wgpuBindGroupLayoutRelease(layout);

    entry: WGPUBindGroupEntry;
    entry.binding = 0;
    entry.buffer = aspect_buffer;
    entry.offset = 0;
    entry.size = 16;

    bind_group_desc: WGPUBindGroupDescriptor;
    bind_group_desc.layout = layout;
    bind_group_desc.entryCount = cast(Native_Size) 1;
    bind_group_desc.entries = *entry;
    bind_group := wgpuDeviceCreateBindGroup(device, *bind_group_desc);
    if !bind_group {
        log_error("triangle: could not create the aspect bind group");
        exit(1);
    }
    defer wgpuBindGroupRelease(bind_group);

    configured_width := width;
    configured_height := height;
    needs_reconfigure := false;

    while true {
        width, height = webgpu_canvas_size();
        if width <= 0 || height <= 0 {
            webgpu_present(surface);
            continue;
        }

        if needs_reconfigure || width != configured_width || height != configured_height {
            configure_triangle_surface(surface, device, format, width, height);
            configured_width = width;
            configured_height = height;
            needs_reconfigure = false;
        }

        aspect := cast(float32) width / cast(float32) height;
        wgpuQueueWriteBuffer(queue, aspect_buffer, 0, *aspect, cast(Native_Size) size_of(float32));

        frame: WGPUSurfaceTexture;
        wgpuSurfaceGetCurrentTexture(surface, *frame);

        if frame.status != .SuccessOptimal && frame.status != .SuccessSuboptimal {
            if frame.texture wgpuTextureRelease(frame.texture);

            if frame.status == .Outdated || frame.status == .Lost {
                needs_reconfigure = true;
                webgpu_present(surface);
                continue;
            }

            if frame.status == .Timeout {
                webgpu_present(surface);
                continue;
            }

            log_error("triangle: could not acquire the browser canvas texture: %", frame.status);
            exit(1);
        }

        if !frame.texture {
            log_error("triangle: WebGPU returned a surface status without a texture");
            exit(1);
        }

        view := wgpuTextureCreateView(frame.texture, null);
        if !view {
            wgpuTextureRelease(frame.texture);
            log_error("triangle: could not create a view for the browser canvas texture");
            exit(1);
        }

        color: WGPURenderPassColorAttachment;
        color.view = view;
        color.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
        color.loadOp = .Clear;
        color.storeOp = .Store;
        color.clearValue = .{ 0.02, 0.02, 0.03, 1.0 };

        pass_desc: WGPURenderPassDescriptor;
        pass_desc.colorAttachmentCount = cast(Native_Size) 1;
        pass_desc.colorAttachments = *color;

        encoder := wgpuDeviceCreateCommandEncoder(device, null);
        if !encoder {
            wgpuTextureViewRelease(view);
            wgpuTextureRelease(frame.texture);
            log_error("triangle: could not create a command encoder");
            exit(1);
        }

        pass := wgpuCommandEncoderBeginRenderPass(encoder, *pass_desc);
        if !pass {
            wgpuCommandEncoderRelease(encoder);
            wgpuTextureViewRelease(view);
            wgpuTextureRelease(frame.texture);
            log_error("triangle: could not begin the render pass");
            exit(1);
        }

        wgpuRenderPassEncoderSetPipeline(pass, pipeline);
        wgpuRenderPassEncoderSetBindGroup(pass, 0, bind_group, 0, null);
        wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
        wgpuRenderPassEncoderEnd(pass);
        wgpuRenderPassEncoderRelease(pass);

        commands := wgpuCommandEncoderFinish(encoder, null);
        wgpuCommandEncoderRelease(encoder);
        if !commands {
            wgpuTextureViewRelease(view);
            wgpuTextureRelease(frame.texture);
            log_error("triangle: could not finish the command encoder");
            exit(1);
        }

        wgpuQueueSubmit(queue, 1, *commands);
        wgpuCommandBufferRelease(commands);
        wgpuTextureViewRelease(view);
        wgpuTextureRelease(frame.texture);

        if frame.status == .SuccessSuboptimal needs_reconfigure = true;

        webgpu_present(surface);
    }
}

configure_triangle_surface :: (surface: WGPUSurface, device: WGPUDevice, format: WGPUTextureFormat, width, height: s32) {
    config: WGPUSurfaceConfiguration;
    config.device = device;
    config.format = format;
    config.usage = .RenderAttachment;
    config.width = cast(u32) width;
    config.height = cast(u32) height;
    config.presentMode = .Fifo;
    config.alphaMode = .Auto;

    wgpuSurfaceConfigure(surface, *config);
}

create_triangle_shader :: (device: WGPUDevice, source: string) -> WGPUShaderModule {
    wgsl: WGPUShaderSourceWGSL;
    wgsl.code = to_string_view(source);

    desc: WGPUShaderModuleDescriptor;
    desc.nextInChain = *wgsl.chain;
    return wgpuDeviceCreateShaderModule(device, *desc);
}
