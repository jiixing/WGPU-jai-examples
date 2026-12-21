// CPU glyph atlas for Microui_WGPU: coverage packed into alpha over a
// 512x512 RGBA8 page with shelf packing and one transparent texel of gutter
// around every glyph. Texel (0, 0) is a reserved opaque white texel that
// rectangle quads sample.
#import "Basic";
FT :: #import "freetype";

ATLAS_SIZE :: 512;
ATLAS_WHITE_TEXEL :: 0;

Glyph :: struct {
    index: u32;
    x: s32;
    y: s32;
    w: s32;
    h: s32;
    left: s32;
    top: s32;
    advance: s32;
}

// Allocates the CPU atlas pixels (white RGB, transparent alpha) and reserves
// the white texel for rectangles.
atlas_init :: (font: *Font) {
    array_resize(*font.pixels, ATLAS_SIZE * ATLAS_SIZE * 4);

    for *byte, index: font.pixels {
        byte.* = 255;
        if index % 4 == 3 byte.* = 0;
    }

    font.pixels[ATLAS_WHITE_TEXEL * 4 + 3] = 255;
    font.shelf_x = 0;
    font.shelf_y = 0;
    font.shelf_height = 0;
}

// Copies coverage into the alpha channel of `destination` rows. The source
// pitch is signed FreeType pitch: the offset to the next downward row, so a
// negative pitch walks upward from the buffer start. Each destination row
// holds `width` RGBA texels at the given stride.
atlas_copy_coverage :: (source: *u8, pitch: s32, width, height: s32, destination: *u8, destination_stride: s32) {
    for row: 0..height - 1 {
        from := source + (cast(s64) row * cast(s64) pitch);
        to := destination + (cast(s64) row * cast(s64) destination_stride);

        for col: 0..width - 1 {
            to[col * 4 + 3] = from[col];
        }
    }
}

#scope_module

// Packs one rendered bitmap into the atlas and returns its placed rect.
// Placement is atomic: the shelf cursor, page pixels and dirty flag change
// only when the whole glyph fits, so a failed pack can be retried by the next
// caller. Returns false when the page is full; nothing is copied then.
atlas_pack_glyph :: (font: *Font, bitmap: *FT.FT_Bitmap_, glyph: *Glyph) -> bool {
    width := cast(s32) bitmap.width;
    height := cast(s32) bitmap.rows;

    if width <= 0 || height <= 0 return true;

    need_w := width + 2;
    need_h := height + 2;

    if need_w > ATLAS_SIZE || need_h > ATLAS_SIZE return false;

    x := font.shelf_x;
    y := font.shelf_y;
    shelf_height := font.shelf_height;

    if need_h > shelf_height || x + need_w > ATLAS_SIZE {
        y += shelf_height;
        x = 0;
        shelf_height = need_h;
    }

    if y + need_h > ATLAS_SIZE return false;

    glyph.x = x + 1;
    glyph.y = y + 1;
    glyph.w = width;
    glyph.h = height;

    destination := font.pixels.data + (cast(s64) glyph.y * ATLAS_SIZE + cast(s64) glyph.x) * 4;
    atlas_copy_coverage(bitmap.buffer, bitmap.pitch, width, height, destination, ATLAS_SIZE * 4);

    font.shelf_x = x + need_w;
    font.shelf_y = y;
    font.shelf_height = shelf_height;
    font.dirty = true;

    return true;
}
