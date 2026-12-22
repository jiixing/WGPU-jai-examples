// The stencil-buffer debug view: the upstream stencilview.wgsl pipeline
// sampling the renderer's depth-stencil attachment through a stencil-only
// view. The sampled view and bind group are cached per attachment
// (texture identity + revision + format) and rebuilt together before
// publishing, so a resize never samples a stale attachment. A stale pair is
// released as soon as the renderer publishes a new attachment, even while
// the view is hidden; the fullscreen pipeline is reused for size-only
// changes and only rebuilt when the colour format changes.

#import "Basic";
#import "Extensions/Assets";
#import "Extensions/WebGPU";

STENCIL_VIEW_SHADER :: "assets/ogpu/stencil/stencilview.wgsl";

Stencil_View_Resources :: struct {
    tStencil: ogpu.Texture_View;
}

Stencil_View :: struct {
    pipeline: ogpu.Fullscreen_Pipeline;
    shader_bytes: [] u8;
    group: ogpu.Bind_Group;
    view: ogpu.Texture_View;
    texture: WGPUTexture;
    revision: u64;
    format: WGPUTextureFormat;
    built: bool;
    // Creation counts let the smoke prove stable frames allocate nothing.
    pipeline_builds: s64;
    view_builds: s64;
    group_builds: s64;
    releases: s64;
}

stencil_view_init :: (view: *Stencil_View) -> bool {
    bytes, loaded := load_asset(STENCIL_VIEW_SHADER);
    if !loaded || bytes.count == 0 {
        log_error("OGPU Stencil: missing or empty stencil view shader '%'", STENCIL_VIEW_SHADER);
        return false;
    }
    view.shader_bytes = bytes;
    return true;
}

// Safe after partial initialization; call before the renderer is destroyed.
stencil_view_free :: (view: *Stencil_View) {
    if view.built stencil_view_release_sample(view);
    ogpu.destroy_fullscreen_pipeline(*view.pipeline);
    array_free(view.shader_bytes);
    view.* = .{};
}

// Post-render callback for the demo frame: stencil blit first (when the
// view mode asks for it), then the GUI overlay last in either mode.
stencil_post_render :: (encoder: WGPUCommandEncoder, color_view: WGPUTextureView,
                        width, height: s32, userdata: *void) -> bool {
    demo := cast(*Stencil_Demo) userdata;
    if !demo return false;

    if demo.gui.params.view == .STENCIL_BUFFER {
        if !stencil_view_blit(demo, encoder, color_view) return false;
    }
    return stencil_gui_overlay(demo, encoder, color_view, width, height);
}

stencil_view_blit :: (demo: *Stencil_Demo, encoder: WGPUCommandEncoder,
                      target_view: WGPUTextureView) -> bool {
    if !stencil_view_resolve(demo) return false;
    if !ogpu.fullscreen_blit(*demo.view.pipeline, encoder, target_view, *demo.view.group) return false;
    demo.stencil_blits += 1;
    return true;
}

// Runs every frame, in either mode: drop the sampled pair when the renderer
// published another attachment (resize/recreate) so its texture can be
// released while the view is hidden.
stencil_view_sync :: (demo: *Stencil_Demo) {
    view := *demo.view;
    if !view.built return;

    texture := ogpu.renderer_depth_texture(*demo.renderer);
    revision := ogpu.renderer_depth_revision(*demo.renderer);
    format := ogpu.renderer_format(*demo.renderer);
    if view.texture == texture && view.revision == revision && view.format == format return;

    stencil_view_release_sample(view);
    // The pipeline depends on the colour format, not the attachment size.
    if format != view.format {
        ogpu.destroy_fullscreen_pipeline(*view.pipeline);
        view.pipeline = .{};
    }
}

#scope_module

// Publishes a sampled view + group for the renderer's current attachment
// when the attachment texture, revision, or colour format changed. The
// replacement pipeline/view/group are built and validated first; the old
// cache stays untouched on failure.
stencil_view_resolve :: (demo: *Stencil_Demo) -> bool {
    view := *demo.view;
    texture := ogpu.renderer_depth_texture(*demo.renderer);
    revision := ogpu.renderer_depth_revision(*demo.renderer);
    format := ogpu.renderer_format(*demo.renderer);

    if view.built && view.texture == texture && view.revision == revision && view.format == format {
        return true;
    }
    if !texture {
        log_error("OGPU Stencil: no depth attachment to sample for the stencil view");
        return false;
    }

    new_pipeline: ogpu.Fullscreen_Pipeline;
    pipeline := *view.pipeline;
    if !view.pipeline.alive || format != view.format {
        created := ogpu.create_fullscreen_pipeline(*new_pipeline, *demo.renderer.gpu,
                                                   *demo.renderer.layout_cache, .{
                                                       label = "stencil-view",
                                                       code = cast(string) view.shader_bytes,
                                                       color_format = format,
                                                   });
        if !created return false;
        pipeline = *new_pipeline;
        view.pipeline_builds += 1;
    }

    desc: WGPUTextureViewDescriptor;
    desc.aspect = .StencilOnly;
    native_view := wgpuTextureCreateView(texture, *desc);
    if !native_view {
        log_error("OGPU Stencil: could not create the stencil-only view");
        if new_pipeline.alive ogpu.destroy_fullscreen_pipeline(*new_pipeline);
        return false;
    }
    view.view_builds += 1;

    stencil_view := ogpu.Texture_View.{
        device = demo.renderer.gpu.device,
        view = native_view,
        format = demo.renderer.depth_format,
        sample_type = .Uint,
    };
    group, group_ok := ogpu.fullscreen_create_bind_group(pipeline, Stencil_View_Resources.{
        tStencil = stencil_view,
    });
    if !group_ok {
        wgpuTextureViewRelease(native_view);
        if new_pipeline.alive ogpu.destroy_fullscreen_pipeline(*new_pipeline);
        return false;
    }
    view.group_builds += 1;

    if view.built stencil_view_release_sample(view);
    if new_pipeline.alive {
        ogpu.destroy_fullscreen_pipeline(*view.pipeline);
        view.pipeline = new_pipeline;
    }
    view.group = group;
    view.view = stencil_view;
    view.texture = texture;
    view.revision = revision;
    view.format = format;
    view.built = true;
    return true;
}

// Drops the sampled view and its bind group, keeping the (format-stable)
// pipeline for reuse on the next selection.
stencil_view_release_sample :: (view: *Stencil_View) {
    if !view.built return;
    ogpu.destroy_bind_group(*view.group);
    if view.view.view wgpuTextureViewRelease(view.view.view);
    view.built = false;
    view.releases += 1;
}
