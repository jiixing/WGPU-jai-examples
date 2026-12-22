// Torus and truncated-cone generators, ported from webgpu-utils' primitives
// (the generators behind OGPU's Torus and Cone classes). Split from
// primitives.jai for the module line limit; they share its winding check
// and float-bytes helper.

Torus_Options :: struct {
    radius := 1.0;
    thickness := 0.24;
    radial_subdivisions := 24;
    body_subdivisions := 12;
    start_angle := 0.0;
    end_angle := PI * 2.0;
}

Cone_Options :: struct {
    bottom_radius := 1.0;
    top_radius := 0.0;
    height := 1.0;
    radial_subdivisions := 24;
    vertical_subdivisions := 1;
    top_cap := true;
    bottom_cap := true;
}

// A torus around the Y axis: `radius` to the tube centre, `thickness` the
// tube radius. Seam vertices are duplicated like upstream so UVs wrap.
create_torus :: (gpu: *GPU_Context, options := Torus_Options.{}) -> geometry: Geometry, success: bool {
    if options.radial_subdivisions < 3 || options.body_subdivisions < 3 {
        log_error("OGPU: torus subdivisions must be at least 3");
        return .{}, false;
    }
    if options.radius <= 0.0 || options.thickness <= 0.0 {
        log_error("OGPU: the torus radius and thickness must be positive");
        return .{}, false;
    }

    radial := options.radial_subdivisions;
    body := options.body_subdivisions;
    radial_parts := radial + 1;
    body_parts := body + 1;

    if radial_parts * body_parts > 65536 {
        log_error("OGPU: the torus needs % vertices; u16 indices support 65536", radial_parts * body_parts);
        return .{}, false;
    }

    positions: [..] float;
    normals: [..] float;
    texcoords: [..] float;
    indices: [..] u16;
    defer array_free(positions);
    defer array_free(normals);
    defer array_free(texcoords);
    defer array_free(indices);

    range := options.end_angle - options.start_angle;

    for slice: 0..body {
        v := cast(float) slice / cast(float) body;
        slice_angle := v * PI * 2.0;
        slice_sin := sin(slice_angle);
        ring_radius := options.radius + slice_sin * options.thickness;
        ny := cos(slice_angle);
        y := ny * options.thickness;
        for ring: 0..radial {
            u := cast(float) ring / cast(float) radial;
            ring_angle := options.start_angle + u * range;
            x_sin := sin(ring_angle);
            z_cos := cos(ring_angle);

            array_add(*positions, x_sin * ring_radius);
            array_add(*positions, y);
            array_add(*positions, z_cos * ring_radius);
            array_add(*normals, x_sin * slice_sin);
            array_add(*normals, ny);
            array_add(*normals, z_cos * slice_sin);
            array_add(*texcoords, u);
            array_add(*texcoords, 1.0 - v);
        }
    }

    for slice: 0..body - 1 {
        for ring: 0..radial - 1 {
            here := radial_parts * slice + ring;
            next_ring := here + 1;
            next_slice := radial_parts * (slice + 1) + ring;

            array_add(*indices, cast(u16) here);
            array_add(*indices, cast(u16) next_slice);
            array_add(*indices, cast(u16) next_ring);
            array_add(*indices, cast(u16) next_slice);
            array_add(*indices, cast(u16) (next_slice + 1));
            array_add(*indices, cast(u16) next_ring);
        }
    }

    assert(primitive_winding_valid(positions, normals, indices, 0), "torus winding disagrees with normals");

    geometry, success = create_geometry(gpu, .[
        .{ location = 0, format = .Float32x3, components = 3, data = float_bytes(positions) },
        .{ location = 1, format = .Float32x3, components = 3, data = float_bytes(normals) },
        .{ location = 2, format = .Float32x2, components = 2, data = float_bytes(texcoords) },
    ], indices);

    if !success return .{}, false;

    geometry.primitive_kind = .TORUS;
    return geometry, true;
}

// A truncated cone centred on the origin (top radius 0 is the pointed apex),
// with optional caps. Row order and the cap-skip index pattern follow the
// upstream generator exactly, quirks included.
create_cone :: (gpu: *GPU_Context, options := Cone_Options.{}) -> geometry: Geometry, success: bool {
    if options.radial_subdivisions < 3 {
        log_error("OGPU: cone radial subdivisions must be at least 3");
        return .{}, false;
    }
    if options.vertical_subdivisions < 1 {
        log_error("OGPU: cone vertical subdivisions must be at least 1");
        return .{}, false;
    }
    if options.bottom_radius < 0.0 || options.top_radius < 0.0 || options.height <= 0.0 {
        log_error("OGPU: cone radii must be non-negative and height positive");
        return .{}, false;
    }

    radial := options.radial_subdivisions;
    vertical := options.vertical_subdivisions;
    extra := (ifx options.top_cap then 2 else 0) + (ifx options.bottom_cap then 2 else 0);
    verts_around := radial + 1;

    if verts_around * (vertical + 1 + extra) > 65536 {
        log_error("OGPU: the cone needs % vertices; u16 indices support 65536",
                  verts_around * (vertical + 1 + extra));
        return .{}, false;
    }

    positions: [..] float;
    normals: [..] float;
    texcoords: [..] float;
    indices: [..] u16;
    defer array_free(positions);
    defer array_free(normals);
    defer array_free(texcoords);
    defer array_free(indices);

    slant := atan2(options.bottom_radius - options.top_radius, options.height);
    cos_slant := cos(slant);
    sin_slant := sin(slant);

    start := ifx options.top_cap then -2 else 0;
    end := vertical + (ifx options.bottom_cap then 2 else 0);

    for yy: start..end {
        v := cast(float) yy / cast(float) vertical;
        y := options.height * v;
        ring_radius: float;
        if yy < 0 {
            y = 0;
            v = 1;
            ring_radius = options.bottom_radius;
        } else if yy > vertical {
            y = options.height;
            v = 1;
            ring_radius = options.top_radius;
        } else {
            ring_radius = options.bottom_radius +
                          (options.top_radius - options.bottom_radius) * (cast(float) yy / cast(float) vertical);
        }
        if yy == -2 || yy == vertical + 2 {
            ring_radius = 0;
            v = 0;
        }
        y -= options.height / 2;

        for ii: 0..radial {
            angle := cast(float) ii * PI * 2.0 / cast(float) radial;
            sin_a := sin(angle);
            cos_a := cos(angle);

            array_add(*positions, sin_a * ring_radius);
            array_add(*positions, y);
            array_add(*positions, cos_a * ring_radius);
            if yy < 0 {
                array_add(*normals, 0.0);
                array_add(*normals, -1.0);
                array_add(*normals, 0.0);
            } else if yy > vertical {
                array_add(*normals, 0.0);
                array_add(*normals, 1.0);
                array_add(*normals, 0.0);
            } else if ring_radius == 0.0 {
                array_add(*normals, 0.0);
                array_add(*normals, 0.0);
                array_add(*normals, 0.0);
            } else {
                array_add(*normals, sin_a * cos_slant);
                array_add(*normals, sin_slant);
                array_add(*normals, cos_a * cos_slant);
            }
            array_add(*texcoords, cast(float) ii / cast(float) radial);
            array_add(*texcoords, 1.0 - v);
        }
    }

    for yy: 0..vertical + extra - 1 {
        if (yy == 1 && options.top_cap) || (yy == vertical + extra - 2 && options.bottom_cap) continue;
        for ii: 0..radial - 1 {
            here := verts_around * yy + ii;
            next := verts_around * (yy + 1) + ii;

            array_add(*indices, cast(u16) here);
            array_add(*indices, cast(u16) (here + 1));
            array_add(*indices, cast(u16) (next + 1));
            array_add(*indices, cast(u16) here);
            array_add(*indices, cast(u16) (next + 1));
            array_add(*indices, cast(u16) next);
        }
    }

    // Cap fans and the pointed apex produce degenerate triangles whose count
    // varies with the radii; the direction check is what matters here.
    assert(primitive_winding_valid(positions, normals, indices, -1), "cone winding disagrees with normals");

    geometry, success = create_geometry(gpu, .[
        .{ location = 0, format = .Float32x3, components = 3, data = float_bytes(positions) },
        .{ location = 1, format = .Float32x3, components = 3, data = float_bytes(normals) },
        .{ location = 2, format = .Float32x2, components = 2, data = float_bytes(texcoords) },
    ], indices);

    if !success return .{}, false;

    geometry.primitive_kind = .CONE;
    return geometry, true;
}
