// Embedded Noto Sans face for Microui_WGPU: compile-time font bytes, the
// runtime FreeType face at one pixel size, glyph-index caching with
// U+FFFD substitution, and the MicroUI text metric callbacks. One face and
// one size per Font; glyphs are resolved on demand and never evicted.
// Changing the size discards the cache and atlas contents.
#import "Basic";
#import "Math";
FileSys :: #import "File";
Mu :: #import "Microui-Jai";
Unicode :: #import "Unicode";

FONT_PIXEL_SIZE :: 18;
REPLACEMENT_CODEPOINT :: 0xFFFD;

// Noto Sans Regular (SIL OFL 1.1, see fonts/OFL.txt), embedded by the
// compiler. The module fails to build when the file is missing or empty.
NOTO_SANS :: #run read_embedded_font();

Font :: struct {
    library: FT.FT_Library;
    face: FT.FT_Face;
    pixel_size: s32;
    ascent: s32;
    line_height: s32;
    pixels: [..] u8;
    shelf_x: s32;
    shelf_y: s32;
    shelf_height: s32;
    glyphs: [..] Glyph;
    replacement_index: u32;
    replacement: Glyph;
    replacement_ready: bool;
    dirty: bool;
    exhausted: bool;
}

font_init :: (font: *Font) -> bool {
    if FT.FT_Init_FreeType(*font.library) != 0 {
        log_error("Microui_WGPU: FT_Init_FreeType failed");
        return false;
    }

    status := FT.FT_New_Memory_Face(font.library, cast(*FT.FT_Byte) NOTO_SANS.data,
                                   cast(FT.FT_Long) NOTO_SANS.count, 0, *font.face);
    if status != 0 {
        log_error("Microui_WGPU: FT_New_Memory_Face failed (%)", status);
        font_release(font);
        return false;
    }

    font.pixel_size = FONT_PIXEL_SIZE;
    if FT.FT_Set_Pixel_Sizes(font.face, 0, cast(u32) font.pixel_size) != 0 {
        log_error("Microui_WGPU: FT_Set_Pixel_Sizes failed");
        font_release(font);
        return false;
    }

    font_update_metrics(font);

    if !font_reset_glyphs(font) {
        log_error("Microui_WGPU: could not rasterize the replacement glyph");
        font_release(font);
        return false;
    }

    return true;
}

font_release :: (font: *Font) {
    if font.face {
        FT.FT_Done_Face(font.face);
        font.face = null;
    }
    if font.library {
        FT.FT_Done_FreeType(font.library);
        font.library = null;
    }
    array_free(font.pixels);
    array_free(font.glyphs);
    font.* = .{};
}

// Resolves one code point to its rasterized glyph: the font's own glyph when
// present, the preloaded replacement glyph for missing code points, and the
// replacement again (reported once) when the atlas page is full.
resolve_glyph :: (font: *Font, codepoint: u32) -> Glyph {
    index := FT.FT_Get_Char_Index(font.face, codepoint);
    if index == 0 index = font.replacement_index;

    for cached: font.glyphs {
        if cached.index == index return cached;
    }

    glyph, rasterized, page_full := rasterize_glyph(font, index);

    if page_full {
        if !font.exhausted {
            font.exhausted = true;
            log_error("Microui_WGPU: glyph atlas is full; new glyphs use the replacement character");
        }
        return font.replacement;
    }

    if !rasterized {
        log_error("Microui_WGPU: could not rasterize glyph % for U+%04X", index, codepoint);
        return font.replacement;
    }

    array_add(*font.glyphs, glyph);
    return glyph;
}

// MicroUI text callbacks, bound to the app's style font at renderer creation.
// Both consume the same glyph records, so measured widths match drawn quads.
text_width :: (font: Mu.Font, str: string) -> int {
    f := cast(*Font) font;
    width := 0;
    offset: s64;

    while offset < str.count {
        width += resolve_glyph(f, decode_next(str, *offset)).advance;
    }

    return width;
}

text_height :: (font: Mu.Font) -> int {
    return cast(int) (cast(*Font) font).line_height;
}

// Decodes the next code point at `offset` and advances past it. Malformed
// UTF-8 consumes one byte and yields the replacement code point, so text
// measurement always makes progress.
decode_next :: (text: string, offset: *s64) -> u32 {
    code, count, status := Unicode.character_utf8_to_utf32(text.data + offset.*, text.count - offset.*, true);

    if status != .CONVERSION_OK || count <= 0 {
        offset.* += 1;
        return REPLACEMENT_CODEPOINT;
    }

    offset.* += count;
    return code;
}

#scope_module

font_update_metrics :: (font: *Font) {
    metrics := font.face.size.metrics;
    font.ascent = cast(s32) (metrics.ascender / 64);
    descent := cast(s32) (-metrics.descender / 64);
    height := cast(s32) (metrics.height / 64);
    font.line_height = max(height, font.ascent + descent);
    if font.line_height <= 0 font.line_height = font.pixel_size;
}

// Clears the atlas and glyph cache, then preloads the replacement glyph at
// the font's current pixel size. Marks the atlas dirty so the cleared page
// is re-uploaded on the next frame.
font_reset_glyphs :: (font: *Font) -> bool {
    atlas_init(font);
    font.glyphs.count = 0;
    font.exhausted = false;

    font.replacement_index = replacement_glyph_index(font.face);
    font.replacement, font.replacement_ready = rasterize_glyph(font, font.replacement_index);
    if !font.replacement_ready return false;

    array_add(*font.glyphs, font.replacement);
    font.dirty = true;
    return true;
}

// Resizes the face and discards every cached glyph (their metrics and atlas
// texels belong to the old size). A failed reset restores the prior size so
// the font stays usable.
font_set_pixel_size :: (font: *Font, pixel_size: s32) -> bool {
    if !font.face || pixel_size <= 0 {
        log_error("Microui_WGPU: invalid font pixel size %", pixel_size);
        return false;
    }
    if pixel_size == font.pixel_size return true;

    prior_size := font.pixel_size;
    if FT.FT_Set_Pixel_Sizes(font.face, 0, cast(u32) pixel_size) != 0 {
        log_error("Microui_WGPU: FT_Set_Pixel_Sizes(%) failed", pixel_size);
        return false;
    }

    font.pixel_size = pixel_size;
    font_update_metrics(font);
    if font_reset_glyphs(font) return true;

    log_error("Microui_WGPU: could not resize the font to %, restoring %", pixel_size, prior_size);
    if FT.FT_Set_Pixel_Sizes(font.face, 0, cast(u32) prior_size) == 0 {
        font.pixel_size = prior_size;
        font_update_metrics(font);
        font_reset_glyphs(font);
    }
    return false;
}

// The glyph drawn for code points the font lacks: U+FFFD when present, else
// U+2022, else '?', else glyph 0 (.notdef).
replacement_glyph_index :: (face: FT.FT_Face) -> u32 {
    codes: [3] u32 = .[REPLACEMENT_CODEPOINT, 0x2022, cast(u32) #char "?"];
    for codepoint: codes {
        index := FT.FT_Get_Char_Index(face, codepoint);
        if index != 0 return index;
    }

    return 0;
}

// Rasterizes one glyph index into the atlas. Space-like glyphs (zero-size
// bitmaps) succeed with only an advance. `page_full` is reported separately
// so the caller can substitute the replacement glyph.
rasterize_glyph :: (font: *Font, index: u32) -> glyph: Glyph, success: bool, page_full: bool {
    if FT.FT_Load_Glyph(font.face, index, FT.FT_LOAD_RENDER) != 0 {
        log_error("Microui_WGPU: FT_Load_Glyph failed for glyph %", index);
        return .{}, false, false;
    }

    slot := font.face.glyph;
    bitmap := *slot.bitmap;

    glyph.index = index;
    glyph.left = cast(s32) slot.bitmap_left;
    glyph.top = cast(s32) slot.bitmap_top;
    glyph.advance = cast(s32) (slot.advance.x / 64);

    if glyph.left < -32768 || glyph.left > 32767 || glyph.top < -32768 || glyph.top > 32767 ||
       glyph.advance < -32768 || glyph.advance > 32767 {
        log_error("Microui_WGPU: glyph % metrics out of range", index);
        return .{}, false, false;
    }

    if bitmap.width == 0 || bitmap.rows == 0 return glyph, true, false;

    if !bitmap.buffer || bitmap.pixel_mode != cast(u8) FT.FT_Pixel_Mode.GRAY || bitmap.num_grays != 256 {
        log_error("Microui_WGPU: glyph % is not 256-level grayscale coverage", index);
        return .{}, false, false;
    }

    pitch_abs := bitmap.pitch;
    if pitch_abs < 0 pitch_abs = -pitch_abs;
    if cast(s32) pitch_abs < cast(s32) bitmap.width {
        log_error("Microui_WGPU: glyph % pitch % is smaller than its width %", index, bitmap.pitch, bitmap.width);
        return .{}, false, false;
    }

    if !atlas_pack_glyph(font, bitmap, *glyph) return glyph, false, true;

    return glyph, true, false;
}

#scope_file

read_embedded_font :: () -> string {
    path := tprint("%fonts/NotoSans-Regular.ttf", #filepath);
    data, ok := FileSys.read_entire_file(path);
    assert(ok && data.count > 0, "Microui_WGPU could not embed its font at %", path);
    return data;
}
