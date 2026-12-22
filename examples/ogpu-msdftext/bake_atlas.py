#!/usr/bin/env python3
"""Bake the MTSDF atlas for the ogpu-msdftext example from the bundled Noto Sans.

Produces examples/assets/ogpu/msdftext/noto-sans-regular.{png,json} in the
msdf-atlas-gen format MSDFFont reads: 48 atlas pixels per em, symmetric
16-pixel distance range, yOrigin bottom. RGB carries the three
orientation-class distance fields (cyan/yellow/magenta edges, median in the
shader), alpha the true signed distance. This mirrors `msdf-atlas-gen -type
mtsdf` parameters; the environment that produced the checked-in assets had
no msdf-atlas-gen binary or C++ toolchain, so the bake is done here with
fontTools outlines and NumPy distance fields instead. See README.md.

Usage: python examples/ogpu-msdftext/bake_atlas.py
"""

import hashlib
import json
import math
import os
import sys

import numpy as np
from PIL import Image
from fontTools.pens.recordingPen import DecomposingRecordingPen, RecordingPen
from fontTools.ttLib import TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
FONT_PATH = os.path.join(ROOT, "modules", "Microui_WGPU", "fonts", "NotoSans-Regular.ttf")
CHARSET_PATH = os.path.join(HERE, "charset.txt")
OUT_DIR = os.path.join(ROOT, "examples", "assets", "ogpu", "msdftext")
OUT_PNG = os.path.join(OUT_DIR, "noto-sans-regular.png")
OUT_JSON = os.path.join(OUT_DIR, "noto-sans-regular.json")

SIZE = 48          # atlas pixels per em
PX_RANGE = 16      # symmetric distance range in atlas pixels
PAD_PX = PX_RANGE // 2
FLAT_TOL_PX = 0.25  # bezier flattening tolerance in atlas pixels
GUTTER = 2


def parse_charset(path):
    cps = []
    for line in open(path):
        line = line.strip()
        if not line:
            continue
        if "-" in line:
            lo, hi = line.split("-", 1)
            cps.extend(range(int(lo, 16), int(hi, 16) + 1))
        else:
            cps.append(int(line, 16))
    return cps


def qcurve_segments(p0, points):
    """Yield flattened polylines for one TrueType quadratic spline run.

    points: off-curve points followed by the final on-curve point. Implied
    on-curve points sit midway between consecutive off-curve points.
    """
    offs = points[:-1]
    end = points[-1]
    if not offs:
        yield [p0, end]
        return
    chain = []
    prev_on = p0
    for i, off in enumerate(offs):
        nxt = offs[i + 1] if i + 1 < len(offs) else end
        if i + 1 < len(offs):
            on = ((off[0] + nxt[0]) / 2.0, (off[1] + nxt[1]) / 2.0)
        else:
            on = end
        chain.append((prev_on, off, on))
        prev_on = on
    for a, c, b in chain:
        yield flatten_quad(a, c, b)


def flatten_quad(a, c, b):
    pts = [a]

    def flat(p0, p1, p2, depth):
        # distance from control point to chord midpoint line (approx curve error)
        mx = (p0[0] + 2 * p1[0] + p2[0]) / 4.0
        my = (p0[1] + 2 * p1[1] + p2[1]) / 4.0
        chx = (p0[0] + p2[0]) / 2.0
        chy = (p0[1] + p2[1]) / 2.0
        err = math.hypot(mx - chx, my - chy)
        if err <= FLAT_TOL_PX or depth >= 16:
            pts.append(p2)
            return
        m01 = ((p0[0] + p1[0]) / 2.0, (p0[1] + p1[1]) / 2.0)
        m12 = ((p1[0] + p2[0]) / 2.0, (p1[1] + p2[1]) / 2.0)
        mm = ((m01[0] + m12[0]) / 2.0, (m01[1] + m12[1]) / 2.0)
        flat(p0, m01, mm, depth + 1)
        flat(mm, m12, p2, depth + 1)

    flat(a, c, b, 0)
    return pts


def flatten_cubic(p0, c1, c2, p3):
    pts = [p0]

    def flat(a, b, c, d, depth):
        mx = (a[0] + 3 * b[0] + 3 * c[0] + d[0]) / 8.0
        my = (a[1] + 3 * b[1] + 3 * c[1] + d[1]) / 8.0
        chx = (a[0] + d[0]) / 2.0
        chy = (a[1] + d[1]) / 2.0
        err = math.hypot(mx - chx, my - chy)
        if err <= FLAT_TOL_PX or depth >= 16:
            pts.append(d)
            return
        ab = ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0)
        bc = ((b[0] + c[0]) / 2.0, (b[1] + c[1]) / 2.0)
        cd = ((c[0] + d[0]) / 2.0, (c[1] + d[1]) / 2.0)
        abc = ((ab[0] + bc[0]) / 2.0, (ab[1] + bc[1]) / 2.0)
        bcd = ((bc[0] + cd[0]) / 2.0, (bc[1] + cd[1]) / 2.0)
        m = ((abc[0] + bcd[0]) / 2.0, (abc[1] + bcd[1]) / 2.0)
        flat(a, ab, abc, m, depth + 1)
        flat(m, bcd, cd, d, depth + 1)

    flat(p0, c1, c2, p3, 0)
    return pts


def glyph_contours_px(glyph_set, name):
    """Flattened contours in font units, closed point loops (composites decomposed)."""
    pen = DecomposingRecordingPen(glyph_set)
    glyph_set[name].draw(pen)
    contours = []
    current = None
    start = None
    for op, pts in pen.value:
        if op == "moveTo":
            current = pts[0]
            start = current
        elif op == "lineTo":
            contours.append([current, pts[0]])
            current = pts[0]
        elif op == "qCurveTo":
            for seg in qcurve_segments(current, pts):
                contours.append(seg)
            current = pts[-1]
        elif op == "curveTo":
            contours.append(flatten_cubic(current, pts[0], pts[1], pts[2]))
            current = pts[2]
        elif op == "closePath":
            if current != start:
                contours.append([current, start])
            current = start
        elif op == "endPath":
            current = None
    # stitch segment runs into loops: consecutive segments share endpoints
    loops = []
    for seg in contours:
        if loops and loops[-1][-1] == seg[0]:
            loops[-1].extend(seg[1:])
        else:
            loops.append(list(seg))
    # scale font units are already em*... pen draws in font units; caller scales
    return loops


def segments_of(loops):
    segs = []
    for loop in loops:
        for a, b in zip(loop, loop[1:]):
            if a != b:
                segs.append((a, b))
    return segs


def channel_class(a, b):
    """msdfgen-style edge colour by direction: 0 cyan, 1 yellow, 2 magenta."""
    ang = math.degrees(math.atan2(b[1] - a[1], b[0] - a[0])) % 180.0
    if ang < 22.5 or ang >= 157.5:
        return 0  # cyan: contributes to G and B
    if ang < 67.5:
        return 1  # yellow: R and G
    if ang < 112.5:
        return 2  # magenta: R and B
    return 1


def bake_glyph(segs_px):
    """Distance fields over the glyph plane. Returns (rgba, plane_px) or None."""
    if not segs_px:
        return None
    xs = [p[0] for s in segs_px for p in s]
    ys = [p[1] for s in segs_px for p in s]
    left = math.floor(min(xs)) - PAD_PX
    right = math.ceil(max(xs)) + PAD_PX
    bottom = math.floor(min(ys)) - PAD_PX
    top = math.ceil(max(ys)) + PAD_PX
    w = max(right - left, 1)
    h = max(top - bottom, 1)

    # pixel centers, x right, y up (row 0 = bottom row of the plane)
    px = (np.arange(left, right, dtype=np.float32) + 0.5)
    py = (np.arange(bottom, top, dtype=np.float32) + 0.5)
    gx, gy = np.meshgrid(px, py)
    fx = gx.ravel()
    fy = gy.ravel()
    n = fx.size

    INF = np.float32(1e9)
    d_all = np.full(n, INF, dtype=np.float32)
    d_class = [np.full(n, INF, dtype=np.float32) for _ in range(3)]
    winding = np.zeros(n, dtype=np.int32)

    for a, b in segs_px:
        ax, ay = a
        bx, by = b
        dx = bx - ax
        dy = by - ay
        # point-segment distance squared
        seg_len2 = dx * dx + dy * dy
        t = ((fx - ax) * dx + (fy - ay) * dy) / seg_len2
        t = np.clip(t, 0.0, 1.0)
        qx = ax + t * dx
        qy = ay + t * dy
        dist2 = (fx - qx) ** 2 + (fy - qy) ** 2
        np.minimum(d_all, dist2, out=d_all)
        cls = channel_class(a, b)
        np.minimum(d_class[cls], dist2, out=d_class[cls])
        # winding number (ray casting, upward/downward crossings)
        is_left = dx * (fy - ay) - (fx - ax) * dy
        if ay <= by:  # upward edge: ay <= py < by
            cross = (ay <= fy) & (fy < by) & (is_left > 0)
            winding += cross.astype(np.int32)
        else:         # downward edge: by <= py < ay
            cross = (by <= fy) & (fy < ay) & (is_left < 0)
            winding -= cross.astype(np.int32)

    # TrueType outer contours wind clockwise (winding -1 inside), holes
    # counter-clockwise, so inside is exactly the non-zero winding pixels.
    sign = np.where(winding != 0, 1.0, -1.0).astype(np.float32)
    d_true = np.sqrt(d_all) * sign

    def chan(dist2):
        d = np.sqrt(np.maximum(dist2, 0.0)) * sign
        v = np.clip(0.5 + d / PX_RANGE, 0.0, 1.0)
        return np.rint(v * 255.0).astype(np.uint8)

    # classes contributing per channel: R = yellow+magenta, G = yellow+cyan, B = cyan+magenta
    d_r = np.minimum(d_class[1], d_class[2])
    d_g = np.minimum(d_class[1], d_class[0])
    d_b = np.minimum(d_class[0], d_class[2])
    # a channel with no contributing edges (degenerate glyph) saturates like true sdf
    d_r = np.where(d_r >= 1e8, d_all, d_r)
    d_g = np.where(d_g >= 1e8, d_all, d_g)
    d_b = np.where(d_b >= 1e8, d_all, d_b)

    rgba = np.empty((h, w, 4), dtype=np.uint8)
    rgba[:, :, 0] = chan(d_r).reshape(h, w)
    rgba[:, :, 1] = chan(d_g).reshape(h, w)
    rgba[:, :, 2] = chan(d_b).reshape(h, w)
    v = np.clip(0.5 + d_true / PX_RANGE, 0.0, 1.0)
    rgba[:, :, 3] = np.rint(v * 255.0).astype(np.uint8).reshape(h, w)
    plane_px = (left, bottom, right, top)
    return rgba, plane_px


def shelf_pack(items, width):
    """items: (key, w, h). Returns placements dict and used height, or None."""
    placements = {}
    x = 0
    y = 0
    shelf_h = 0
    for key, w, h in sorted(items, key=lambda it: -it[2]):
        if w > width:
            return None
        if x + w > width:
            x = 0
            y += shelf_h + GUTTER
            shelf_h = 0
        placements[key] = (x, y)
        x += w + GUTTER
        shelf_h = max(shelf_h, h)
    return placements, y + shelf_h


def pair_advance(subtable, left, right):
    if left not in subtable.Coverage.glyphs:
        return None
    if subtable.Format == 1:
        index = subtable.Coverage.glyphs.index(left)
        for pair in subtable.PairSet[index].PairValueRecord:
            if pair.SecondGlyph == right:
                return getattr(pair.Value1, "XAdvance", 0)
        return None
    left_class = subtable.ClassDef1.classDefs.get(left, 0)
    right_class = subtable.ClassDef2.classDefs.get(right, 0)
    pair = subtable.Class1Record[left_class].Class2Record[right_class]
    return getattr(pair.Value1, "XAdvance", 0)


def bake_kerning(font, cmap, cps, upem):
    """Horizontal GPOS pair advances for the bundled Latin character set."""
    gpos = font["GPOS"].table
    latin = next(record.Script for record in gpos.ScriptList.ScriptRecord if record.ScriptTag == "latn")
    indices = dict.fromkeys(
        lookup for index in latin.DefaultLangSys.FeatureIndex
        if (feature := gpos.FeatureList.FeatureRecord[index]).FeatureTag == "kern"
        for lookup in feature.Feature.LookupListIndex
    )
    lookups = []
    for index in indices:
        lookup = gpos.LookupList.Lookup[index]
        if lookup.LookupType == 2:
            lookups.append(lookup.SubTable)
        elif lookup.LookupType == 9:
            lookups.append([sub.ExtSubTable for sub in lookup.SubTable if sub.ExtensionLookupType == 2])
    glyphs = [(cp, cmap.get(cp, cmap[0x3F])) for cp in cps]
    kerning = []
    for first, left in glyphs:
        for second, right in glyphs:
            advance = 0
            for lookup in lookups:
                for subtable in lookup:
                    adjustment = pair_advance(subtable, left, right)
                    if adjustment is not None:
                        advance += adjustment
                        break
            if advance:
                kerning.append({"unicode1": first, "unicode2": second, "advance": round(advance / upem, 6)})
    return kerning


def main():
    font_bytes = open(FONT_PATH, "rb").read()
    sha = hashlib.sha256(font_bytes).hexdigest()
    font = TTFont(FONT_PATH)
    upem = float(font["head"].unitsPerEm)
    cmap = font.getBestCmap()
    glyph_set = font.getGlyphSet()
    hmtx = font["hmtx"]

    cps = parse_charset(CHARSET_PATH)
    fallback_cp = 0x3F  # '?'

    baked = {}  # cp -> dict(advance_em, rgba or None, plane_em or None, w, h)
    for cp in cps:
        name = cmap.get(cp) or cmap[fallback_cp]
        advance = hmtx[name][0] / upem
        loops_fu = glyph_contours_px(glyph_set, name)
        segs_fu = segments_of(loops_fu)
        if not segs_fu:
            baked[cp] = dict(advance=advance, rgba=None, plane=None, w=0, h=0)
            continue
        scale = SIZE / upem
        segs_px = [((a[0] * scale, a[1] * scale), (b[0] * scale, b[1] * scale)) for a, b in segs_fu]
        result = bake_glyph(segs_px)
        if result is None:
            baked[cp] = dict(advance=advance, rgba=None, plane=None, w=0, h=0)
            continue
        rgba, (pl, pb, pr, pt) = result
        plane_em = (pl / SIZE, pb / SIZE, pr / SIZE, pt / SIZE)
        baked[cp] = dict(advance=advance, rgba=rgba, plane=plane_em, w=rgba.shape[1], h=rgba.shape[0])

    items = [(cp, b["w"], b["h"]) for cp, b in baked.items() if b["rgba"] is not None]
    pack = None
    for width, height in [(1024, 512), (1024, 1024), (2048, 1024), (2048, 2048), (4096, 2048)]:
        got = shelf_pack(items, width)
        if got is None:
            continue
        placements, used_h = got
        if used_h <= height:
            pack = (placements, width, height)
            break
    if pack is None:
        print("atlas does not fit", file=sys.stderr)
        return 1
    placements, atlas_w, atlas_h = pack

    atlas = np.zeros((atlas_h, atlas_w, 4), dtype=np.uint8)
    glyphs_json = []
    for cp in cps:
        b = baked[cp]
        entry = {"unicode": cp, "advance": round(b["advance"], 6)}
        if b["rgba"] is not None:
            x, y_bottom = placements[cp]
            h, w = b["h"], b["w"]
            # Anchor the packed shelves to the bottom and flip the y-up glyph rows into the image.
            atlas[atlas_h - y_bottom - h: atlas_h - y_bottom, x: x + w] = np.flipud(b["rgba"])
            pl, pb, pr, pt = b["plane"]
            entry["planeBounds"] = {"left": round(pl, 6), "bottom": round(pb, 6),
                                    "right": round(pr, 6), "top": round(pt, 6)}
            # atlasBounds in from-bottom coordinates (yOrigin bottom)
            entry["atlasBounds"] = {"left": x, "bottom": y_bottom, "right": x + w, "top": y_bottom + h}
        else:
            # Extensions/Json requires every field; zero bounds mark the
            # advance-only glyphs (msdf-atlas-gen would omit the keys).
            entry["planeBounds"] = {"left": 0.0, "bottom": 0.0, "right": 0.0, "top": 0.0}
            entry["atlasBounds"] = {"left": 0, "bottom": 0, "right": 0, "top": 0}
        glyphs_json.append(entry)

    hhea = font["hhea"]
    post = font["post"]
    doc = {
        "atlas": {
            "type": "mtsdf",
            "distanceRange": PX_RANGE,
            "distanceRangeEm": round(PX_RANGE / SIZE, 6),
            "size": SIZE,
            "width": atlas_w,
            "height": atlas_h,
            "yOrigin": "bottom",
        },
        "metrics": {
            "emSize": int(upem),
            "lineHeight": round((hhea.ascender - hhea.descender + hhea.lineGap) / upem, 6),
            "ascender": round(hhea.ascender / upem, 6),
            "descender": round(hhea.descender / upem, 6),
            "underlineY": round(post.underlinePosition / upem, 6),
            "underlineThickness": round(post.underlineThickness / upem, 6),
        },
        "glyphs": glyphs_json,
        "kerning": bake_kerning(font, cmap, cps, upem),
    }

    os.makedirs(OUT_DIR, exist_ok=True)
    Image.fromarray(atlas, "RGBA").save(OUT_PNG)
    with open(OUT_JSON, "w") as fh:
        json.dump(doc, fh, indent=1)
    print(f"font sha256 {sha}")
    print(f"atlas {atlas_w}x{atlas_h}, {len(glyphs_json)} glyphs -> {OUT_PNG}, {OUT_JSON}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
