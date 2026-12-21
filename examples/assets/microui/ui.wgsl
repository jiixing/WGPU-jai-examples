// Shared MicroUI renderer shader (modules/Microui_WGPU). One file serves
// both stages of the decorated pipeline; the vertex entry declares its
// inputs by location (the pipeline's generated VertexInput struct is
// unused). Texcoords address texels of the 512x512 glyph atlas; rectangle
// quads sample the reserved opaque white texel at (0, 0).

@group(0) @binding(0) var glyph_atlas: texture_2d<f32>;

struct Ui_Output {
    @builtin(position) position: vec4f,
    @location(0) tint: vec4f,
    @location(1) texcoord: vec2f,
};

@vertex
fn ui_vs(@location(0) position: vec2f, @location(1) tint: vec4f, @location(2) texcoord: vec2f) -> Ui_Output {
    var output: Ui_Output;
    output.position = vec4f(position, 0.0, 1.0);
    output.tint = tint;
    output.texcoord = texcoord;
    return output;
}

@fragment
fn ui_fs(input: Ui_Output) -> @location(0) vec4f {
    let coverage = textureLoad(glyph_atlas, vec2i(input.texcoord), 0).a;
    return vec4f(input.tint.rgb, input.tint.a * coverage);
}
