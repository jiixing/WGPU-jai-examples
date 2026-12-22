struct Circle {
    color: vec4f,
    frame_size: vec2f,
};

@group(0) @binding(0) var<uniform> circle: Circle;

@vertex
fn circle_vs(@builtin(vertex_index) vertex_index: u32) -> @builtin(position) vec4f {
    var positions = array<vec2f, 3>(
        vec2f(-1.0, -1.0),
        vec2f(3.0, -1.0),
        vec2f(-1.0, 3.0),
    );
    return vec4f(positions[vertex_index], 0.0, 1.0);
}

@fragment
fn circle_fs(@builtin(position) frag_coord: vec4f) -> @location(0) vec4f {
    let center = circle.frame_size * 0.5;
    let radius = min(circle.frame_size.x, circle.frame_size.y) * 0.25;
    if (distance(frag_coord.xy, center) > radius) {
        discard;
    }
    return circle.color;
}
