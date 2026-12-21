// Baked MTSDF atlas loading for ogpu-msdftext: msdf-atlas-gen JSON parsing and
// validation, normalization to y-up planes and top-down UVs (the upstream
// MSDFFont semantics), and the single-mip linear RGBA8 texture plus clamp
// sampler the text shader samples. The PNG is decoded straight (no
// premultiply), so RGB and alpha distance data survive independently.

#import "Basic";
#import "Extensions/Assets";
Json :: #import "Extensions/Json";
#import "Extensions/WebGPU";
support :: #import "Example_Support";
ogpu :: #import "OGPU";

MSDF_ATLAS_JSON :: "assets/ogpu/msdftext/noto-sans-regular.json";
MSDF_ATLAS_PNG :: "assets/ogpu/msdftext/noto-sans-regular.png";

// Decoded atlas shapes. Field names match the msdf-atlas-gen JSON keys
// exactly; absent bounds decode to zeroes and read as advance-only glyphs.
Msdf_Bounds_File :: struct {
    left: float;
    bottom: float;
    top: float;
    right: float;
}

Msdf_Glyph_File :: struct {
    unicode: s32;
    advance: float;
    // Advance-only glyphs (spaces) carry zero bounds in our baked JSON:
    // Extensions/Json requires every field, unlike msdf-atlas-gen output
    // which omits them. Zero extents read as advance-only below.
    planeBounds: Msdf_Bounds_File;
    atlasBounds: Msdf_Bounds_File;
}

Msdf_Atlas_Info_File :: struct {
    type: string;
    distanceRange: float;
    distanceRangeEm: float;
    size: float;
    width: s32;
    height: s32;
    yOrigin: string;
}

Msdf_Metrics_File :: struct {
    emSize: float;
    lineHeight: float;
    ascender: float;
    descender: float;
    underlineY: float;
    underlineThickness: float;
}

Msdf_Kerning_File :: struct {
    unicode1: s32;
    unicode2: s32;
    advance: float;
}

Msdf_Atlas_File :: struct {
    atlas: Msdf_Atlas_Info_File;
    metrics: Msdf_Metrics_File;
    glyphs: [..] Msdf_Glyph_File;
    kerning: [..] Msdf_Kerning_File;
}

// Runtime glyph in em space: plane [left, bottom, right, top] y-up, uv
// [bottom-left, top-right] in top-down texture coordinates, as the WGSL
// vertex shader mixes them by quad corner.
Msdf_Glyph :: struct {
    unicode: u32;
    advance: float;
    has_plane: bool;
    plane: [4] float;
    uv: [4] float;
}

Msdf_Kerning :: struct {
    first: u32;
    second: u32;
    advance: float;
}

Msdf_Font :: struct {
    glyphs: [..] Msdf_Glyph;
    kerning: [..] Msdf_Kerning;
    em_size: float;
    line_height: float;
    ascender: float;
    descender: float;
    underline_y: float;
    underline_thickness: float;
    px_range: float;
    em_px: float;
    pad_em: float;
    texture: ogpu.Texture;
    sampler: ogpu.Sampler;
    loaded: bool;
}

msdf_font_load :: (font: *Msdf_Font, gpu: *ogpu.GPU_Context,
                   json_path := MSDF_ATLAS_JSON, png_path := MSDF_ATLAS_PNG) -> bool {
    file, file_ok := msdf_load_atlas_file(json_path);
    if !file_ok return false;
    defer msdf_free_atlas_file(*file);

    if !msdf_font_validate(*file) return false;

    if !msdf_font_fill(font, *file) return false;

    image, image_ok := support.load_rgba8(png_path);
    if !image_ok {
        msdf_font_free(font);
        return false;
    }
    defer support.free_rgba8(*image);

    if image.width != file.atlas.width || image.height != file.atlas.height ||
       image.pixels.count != file.atlas.width * file.atlas.height * 4 {
        log_error("OGPU MSDFText: atlas image %x% does not match the JSON atlas %x%",
                  image.width, image.height, file.atlas.width, file.atlas.height);
        msdf_font_free(font);
        return false;
    }

    texture_ok: bool;
    font.texture, texture_ok = ogpu.create_texture_rgba8(gpu, image.width, image.height,
                                                         image.pixels, "msdf-atlas", 1);
    if !texture_ok {
        msdf_font_free(font);
        return false;
    }

    sampler_ok: bool;
    font.sampler, sampler_ok = ogpu.create_sampler(gpu, "msdf-atlas-sampler", .Linear, .Linear);
    if !sampler_ok {
        msdf_font_free(font);
        return false;
    }

    font.loaded = true;
    return true;
}

msdf_font_free :: (font: *Msdf_Font) {
    ogpu.destroy_texture(*font.texture);
    ogpu.destroy_sampler(*font.sampler);
    array_free(font.glyphs);
    array_free(font.kerning);
    font.* = .{};
}

msdf_font_glyph :: (font: *Msdf_Font, codepoint: u32) -> *Msdf_Glyph {
    for *glyph: font.glyphs {
        if glyph.unicode == codepoint return glyph;
    }
    return null;
}

msdf_font_kerning :: (font: *Msdf_Font, first, second: u32) -> float {
    for pair: font.kerning {
        if pair.first == first && pair.second == second return pair.advance;
    }
    return 0;
}

// Validates a decoded atlas before any GPU resource exists: MTSDF type,
// finite metrics, positive symmetric distance range, dimensions, unique
// supported code points, and paired plane/atlas bounds inside the atlas.
msdf_font_validate :: (file: *Msdf_Atlas_File) -> bool {
    atlas := file.atlas;

    if atlas.type != "mtsdf" {
        log_error("OGPU MSDFText: atlas type '%' is not mtsdf", atlas.type);
        return false;
    }
    if atlas.yOrigin != "bottom" && atlas.yOrigin != "top" {
        log_error("OGPU MSDFText: atlas yOrigin '%' is unsupported", atlas.yOrigin);
        return false;
    }
    flip: float = ifx atlas.yOrigin == "top" then -1.0 else 1.0;
    if !msdf_finite(atlas.distanceRange) || atlas.distanceRange <= 0 ||
       !msdf_finite(atlas.size) || atlas.size <= 0 {
        log_error("OGPU MSDFText: invalid atlas distance range % / size %", atlas.distanceRange, atlas.size);
        return false;
    }
    if atlas.width <= 0 || atlas.height <= 0 {
        log_error("OGPU MSDFText: invalid atlas dimensions %x%", atlas.width, atlas.height);
        return false;
    }

    metrics := file.metrics;
    if !msdf_finite(metrics.emSize) || metrics.emSize <= 0 ||
       !msdf_finite(metrics.lineHeight) || metrics.lineHeight <= 0 ||
       !msdf_finite(metrics.ascender) || !msdf_finite(metrics.descender) ||
       (metrics.ascender - metrics.descender) * flip <= 0 ||
       !msdf_finite(metrics.underlineY) || !msdf_finite(metrics.underlineThickness) {
        log_error("OGPU MSDFText: invalid atlas metrics (em %, line %, ascender %, descender %)",
                  metrics.emSize, metrics.lineHeight, metrics.ascender, metrics.descender);
        return false;
    }

    if file.glyphs.count == 0 {
        log_error("OGPU MSDFText: atlas has no glyphs");
        return false;
    }

    for index: 0..file.glyphs.count - 1 {
        glyph := file.glyphs[index];
        if glyph.unicode < 0 || glyph.unicode > 0x10ffff {
            log_error("OGPU MSDFText: glyph code point % is out of range", glyph.unicode);
            return false;
        }
        for other: index + 1..file.glyphs.count - 1 {
            if file.glyphs[other].unicode == glyph.unicode {
                log_error("OGPU MSDFText: duplicate glyph for U+%", glyph.unicode);
                return false;
            }
        }
        if !msdf_finite(glyph.advance) || glyph.advance < 0 {
            log_error("OGPU MSDFText: glyph U+% has invalid advance %", glyph.unicode, glyph.advance);
            return false;
        }

        plane := glyph.planeBounds;
        bounds := glyph.atlasBounds;
        if !msdf_finite(plane.left) || !msdf_finite(plane.bottom) ||
           !msdf_finite(plane.right) || !msdf_finite(plane.top) ||
           !msdf_finite(bounds.left) || !msdf_finite(bounds.bottom) ||
           !msdf_finite(bounds.right) || !msdf_finite(bounds.top) {
            log_error("OGPU MSDFText: glyph U+% has non-finite bounds", glyph.unicode);
            return false;
        }
        if plane.left == 0 && plane.right == 0 && plane.bottom == 0 && plane.top == 0 &&
           bounds.left == 0 && bounds.right == 0 && bounds.bottom == 0 && bounds.top == 0 continue;

        if plane.right <= plane.left || (plane.top - plane.bottom) * flip <= 0 ||
           bounds.right <= bounds.left || (bounds.top - bounds.bottom) * flip <= 0 {
            log_error("OGPU MSDFText: glyph U+% has invalid plane/atlas bounds", glyph.unicode);
            return false;
        }
        if bounds.left < 0 || min(bounds.bottom, bounds.top) < 0 ||
           bounds.right > cast(float) atlas.width || max(bounds.bottom, bounds.top) > cast(float) atlas.height {
            log_error("OGPU MSDFText: glyph U+% atlas bounds (% .. % .. % .. %) escape the %x% atlas",
                      glyph.unicode, bounds.left, bounds.right, bounds.bottom, bounds.top,
                      atlas.width, atlas.height);
            return false;
        }
    }

    for pair: file.kerning {
        if !msdf_finite(pair.advance) {
            log_error("OGPU MSDFText: kerning pair U+%/U+% is not finite", pair.unicode1, pair.unicode2);
            return false;
        }
    }

    return true;
}

#scope_module

msdf_finite :: (value: float) -> bool {
    return value == value && value < 1.0e30 && value > -1.0e30;
}

msdf_load_atlas_file :: (path: string) -> file: Msdf_Atlas_File, success: bool {
    bytes, found := load_asset(path);
    if !found || bytes.count == 0 {
        log_error("OGPU MSDFText: could not read the atlas JSON '%'", path);
        return .{}, false;
    }
    defer array_free(bytes);

    error: Json.Json_Error;
    file, error = Json.from_json(Msdf_Atlas_File, cast(string) bytes);
    defer Json.free_json(*error);

    if error.kind != .NONE {
        log_error("OGPU MSDFText: atlas JSON '%' is invalid at line %, column % (%): %",
                  path, error.line, error.column, error.path, error.message);
        Json.free_json(*file);
        return .{}, false;
    }

    return file, true;
}

msdf_free_atlas_file :: (file: *Msdf_Atlas_File) {
    Json.free_json(file);
}

// Copies decoded glyphs into the runtime font, normalizing y origins the way
// the upstream MSDFFont does: planes y-up, UVs top-down with the bottom-left
// corner first, matching the WGSL quad mix.
msdf_font_fill :: (font: *Msdf_Font, file: *Msdf_Atlas_File) -> bool {
    atlas := file.atlas;
    flip: float = ifx atlas.yOrigin == "top" then -1.0 else 1.0;
    atlas_w := cast(float) atlas.width;
    atlas_h := cast(float) atlas.height;

    for source: file.glyphs {
        glyph := Msdf_Glyph.{
            unicode = cast(u32) source.unicode,
            advance = source.advance,
        };

        plane := source.planeBounds;
        bounds := source.atlasBounds;
        if plane.right > plane.left && (plane.top - plane.bottom) * flip > 0 {
            glyph.has_plane = true;
            bottom := min(plane.bottom * flip, plane.top * flip);
            top := max(plane.bottom * flip, plane.top * flip);
            glyph.plane = .[plane.left, bottom, plane.right, top];

            at_bottom := ifx flip == 1.0 then 1.0 - bounds.bottom / atlas_h else bounds.bottom / atlas_h;
            at_top := ifx flip == 1.0 then 1.0 - bounds.top / atlas_h else bounds.top / atlas_h;
            glyph.uv = .[bounds.left / atlas_w, at_bottom, bounds.right / atlas_w, at_top];
        }

        array_add(*font.glyphs, glyph);
    }

    for pair: file.kerning {
        array_add(*font.kerning, Msdf_Kerning.{
            first = cast(u32) pair.unicode1,
            second = cast(u32) pair.unicode2,
            advance = pair.advance,
        });
    }

    metrics := file.metrics;
    font.em_size = metrics.emSize;
    font.line_height = metrics.lineHeight;
    font.ascender = ifx metrics.ascender < 0 then -metrics.ascender else metrics.ascender;
    font.descender = ifx metrics.descender > 0 then -metrics.descender else metrics.descender;
    font.underline_y = metrics.underlineY * flip;
    font.underline_thickness = metrics.underlineThickness;
    font.px_range = atlas.distanceRange;
    font.em_px = atlas.size;
    font.pad_em = (atlas.distanceRange / 2) / atlas.size;

    if !msdf_font_glyph(font, 0x3f) || !msdf_font_glyph(font, 0xfffd) {
        log_error("OGPU MSDFText: atlas lacks the '?' or U+FFFD fallback glyphs");
        msdf_font_free(font);
        return false;
    }

    return true;
}
