// CPU text layout over an Msdf_Font, ported from the upstream layoutText:
// greedy word wrap in em space, per-char/word/line boxes hugging the ink
// (plane inset by the sdf pad), centered alignment and anchors. Layout
// space is world units scaled by `size`, +x right, +y up; boxes are
// [left, bottom, right, top].

#import "Basic";
Unicode :: #import "Unicode";

Laid_Glyph :: struct {
    rect: [4] float;
    uv: [4] float;
    char_id: float;
    word_id: float;
    line_id: float;
    char_box: [4] float;
    word_box: [4] float;
    line_box: [4] float;
}

Text_Layout :: struct {
    glyphs: [..] Laid_Glyph;
    counts: [3] s32; // chars, words, lines
    bounds: [4] float;
    width: float;
    height: float;
}

text_layout_free :: (layout: *Text_Layout) {
    array_free(layout.glyphs);
    layout.* = .{};
}

// Lays out `text` at the given size/wrap (world units) with line height and
// letter spacing in em, centered both ways. The result owns its glyph array;
// release it with text_layout_free.
layout_text :: (font: *Msdf_Font, text: string, size: float, width: float,
                line_height: float, letter_spacing: float) -> layout: Text_Layout {
    ascender := font.ascender;
    descender := font.descender;
    pad := font.pad_em;
    wrap := width / size;
    fallback := msdf_font_glyph(font, 0x3f);

    codepoints: [..] u32;
    offset: s64;
    while offset < cast(s64) text.count {
        code, count, status := Unicode.character_utf8_to_utf32(text.data + offset,
                                                              cast(s64) text.count - offset, true);
        if status != .CONVERSION_OK || count <= 0 {
            offset += 1;
            array_add(*codepoints, 0xfffd);
        } else {
            offset += count;
            array_add(*codepoints, cast(u32) code);
        }
    }

    lines: [..] Temp_Line;
    array_add(*lines, Temp_Line.{});

    pen: float;
    prev: u32;
    word_open := false;
    for cp, index: codepoints {
        if cp == 0x0d continue;

        if cp == 0x0a {
            array_add(*lines, Temp_Line.{});
            word_open = false;
            pen = 0;
            prev = 0;
            continue;
        }

        glyph := msdf_font_glyph(font, cp);
        if !glyph glyph = fallback;
        if !glyph continue;

        if text_is_space(cp) {
            word_open = false;
            pen += (glyph.advance + letter_spacing) * (ifx cp == 0x09 then 4.0 else 1.0);
            prev = cp;
            continue;
        }

        if !word_open {
            array_add(*lines[lines.count - 1].words, Temp_Word.{});
            word_open = true;
        }

        word_index := lines[lines.count - 1].words.count - 1;
        pen += msdf_font_kerning(font, prev, cp);
        array_add(*lines[lines.count - 1].words[word_index].glyphs, Temp_Glyph.{ glyph = glyph, x = pen });
        lines[lines.count - 1].words[word_index].x1 = pen + glyph.advance;
        pen += glyph.advance + letter_spacing;
        prev = cp;

        next_cp: u32 = 0;
        has_next := index + 1 < codepoints.count;
        if has_next next_cp = codepoints[index + 1];
        word_ends := !has_next || text_is_space(next_cp) || next_cp == 0x0a;
        current := lines[lines.count - 1].words[word_index];
        if word_ends && current.x1 > wrap && lines[lines.count - 1].words.count > 1 {
            // Move the overflowing word to a fresh line, shifting it to x=0.
            // The word's glyph array moves with the struct copy; the pop
            // below drops the source header without freeing the buffer.
            moved := current;
            lines[lines.count - 1].words.count -= 1;

            shift := moved.glyphs[0].x;
            for *moved_glyph: moved.glyphs moved_glyph.x -= shift;
            moved.x1 -= shift;

            array_add(*lines, Temp_Line.{});
            array_add(*lines[lines.count - 1].words, moved);
            pen = moved.x1 + letter_spacing;
            prev = cp;
        }
    }

    line_widths: [..] float;
    defer array_free(line_widths);
    block_width: float;
    for line: lines {
        line_w: float = ifx line.words.count > 0 then line.words[line.words.count - 1].x1 else 0.0;
        array_add(*line_widths, line_w);
        block_width = max(block_width, line_w);
    }

    block_height := ascender - descender + line_height * cast(float) (lines.count - 1);
    top := 0.5 * block_height;
    left := -0.5 * block_width;

    word_boxes: [..][4] float;
    defer array_free(word_boxes);

    for line, line_index: lines {
        base := top - ascender - cast(float) line_index * line_height;
        dx := left + (block_width - line_widths[line_index]) * 0.5;

        line_box := text_empty_box();
        text_grow_box(*line_box, dx, base + descender, dx, base + ascender);
        first_glyph := layout.glyphs.count;
        first_word := word_boxes.count;

        for word: line.words {
            word_box := text_empty_box();
            for temp: word.glyphs {
                g := temp.glyph;
                px := dx + temp.x;
                char_box: [4] float = .[px, 0, px + g.advance, 0];
                if g.has_plane {
                    char_box[0] = min(char_box[0], px + g.plane[0] + pad);
                    char_box[2] = max(char_box[2], px + g.plane[2] - pad);
                    text_grow_box(*line_box, TEXT_INF, base + g.plane[1] + pad,
                                  -TEXT_INF, base + g.plane[3] - pad);
                    array_add(*layout.glyphs, Laid_Glyph.{
                        rect = .[px + g.plane[0], base + g.plane[1], px + g.plane[2], base + g.plane[3]],
                        uv = g.uv,
                        char_id = cast(float) layout.glyphs.count,
                        word_id = cast(float) word_boxes.count,
                        line_id = cast(float) line_index,
                        char_box = char_box,
                    });
                }
                text_grow_box(*word_box, char_box[0], TEXT_INF, char_box[2], -TEXT_INF);
            }
            array_add(*word_boxes, word_box);
            text_grow_box(*line_box, word_box[0], TEXT_INF, word_box[2], -TEXT_INF);
        }

        for glyph_index: first_glyph..layout.glyphs.count - 1 {
            layout.glyphs[glyph_index].char_box[1] = line_box[1];
            layout.glyphs[glyph_index].char_box[3] = line_box[3];
        }
        for word_index: first_word..word_boxes.count - 1 {
            word_boxes[word_index][1] = line_box[1];
            word_boxes[word_index][3] = line_box[3];
        }
        for glyph_index: first_glyph..layout.glyphs.count - 1 {
            layout.glyphs[glyph_index].word_box = word_boxes[cast(s64) layout.glyphs[glyph_index].word_id];
            layout.glyphs[glyph_index].line_box = line_box;
        }
    }

    layout.counts = .[cast(s32) layout.glyphs.count, cast(s32) word_boxes.count, cast(s32) lines.count];
    layout.width = block_width * size;
    layout.height = block_height * size;
    layout.bounds = .[0, 0, 0, 0];

    bounds := text_empty_box();
    for *glyph: layout.glyphs {
        for component: 0..3 {
            glyph.rect[component] *= size;
            glyph.char_box[component] *= size;
            glyph.word_box[component] *= size;
            glyph.line_box[component] *= size;
        }
        text_grow_box(*bounds, glyph.rect[0], glyph.rect[1], glyph.rect[2], glyph.rect[3]);
    }
    if layout.glyphs.count > 0 layout.bounds = bounds;

    text_layout_free_temps(codepoints, lines);
    return layout;
}

#scope_module

TEXT_INF :: 1.0e30;

Temp_Glyph :: struct {
    glyph: *Msdf_Glyph;
    x: float;
}

Temp_Word :: struct {
    glyphs: [..] Temp_Glyph;
    x1: float;
}

Temp_Line :: struct {
    words: [..] Temp_Word;
}

text_is_space :: (cp: u32) -> bool {
    return cp == 0x20 || cp == 0x09 || cp == 0xa0 || cp == 0x3000;
}

text_empty_box :: () -> [4] float {
    return .[TEXT_INF, TEXT_INF, -TEXT_INF, -TEXT_INF];
}

text_grow_box :: (box: *[4] float, left, bottom, right, top: float) {
    box.*[0] = min(box.*[0], left);
    box.*[1] = min(box.*[1], bottom);
    box.*[2] = max(box.*[2], right);
    box.*[3] = max(box.*[3], top);
}

text_layout_free_temps :: (codepoints: [..] u32, lines: [..] Temp_Line) {
    array_free(codepoints);
    for line: lines {
        for word: line.words array_free(word.glyphs);
        array_free(line.words);
    }
    array_free(lines);
}
