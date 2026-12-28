#!/usr/bin/env python3
"""Build Assets/Fonts/MonetIcons.ttf from the validated 64px small-icon geometry.

The small UI icons (close / maximize / minimize / chevrons / triangles / plus / minus /
panel toggle / check / radio) all used to ship as separate 64x64 BLP masks.  They are
single-colour stencils, so they can live in one outline icon font and be drawn by a
FontString with SetTextColor — no texture file / atlas lookup per icon.

Geometry source: tools/regen-textures.js V2 line-art master (64x64 canvas, centre 32,
stroke 3px, butt caps, miter joins).  The whole 64px grid is scaled by SCALE around the
centre so a glyph drawn at ~20px has the same optical weight as the old pixel-font ×.

Codepoints (Private Use Area):
  E001 close        E002 maximize     E003 minimize
  E004 chevron_up   E005 chevron_dn   E006 chevron_lt   E007 chevron_rt
  E008 tri_up       E009 tri_down     E00A tri_left     E00B tri_right
  E00C plus         E00D minus        E00E panel_toggle
  E00F check        E010 radio        E011 chevron_lt_minus  E012 chevron_rt_plus

Run:  python tools/build-icon-font.py
Dependency (dev only): fonttools  (pip install fonttools)
"""
from __future__ import annotations

import math
import os

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Assets", "Fonts", "MonetIcons.ttf")

EM = 1000
SCALE = 26.0          # 1 grid unit (of the 64px master) -> 26 font units; 22u glyph = 572/1000 em
HALF_STROKE = 1.5     # ICON_T = 3 on the 64px master

# name -> codepoint
CMAP = {
    "icon_close":        0xE001,
    "icon_maximize":     0xE002,
    "icon_minimize":     0xE003,
    "icon_chevron_up":   0xE004,
    "icon_chevron_down": 0xE005,
    "icon_chevron_left": 0xE006,
    "icon_chevron_right": 0xE007,
    "icon_tri_up":       0xE008,
    "icon_tri_down":     0xE009,
    "icon_tri_left":     0xE00A,
    "icon_tri_right":    0xE00B,
    "icon_plus":         0xE00C,
    "icon_minus":        0xE00D,
    "icon_panel_toggle": 0xE00E,
    "icon_check":        0xE00F,
    "icon_radio":        0xE010,
    "icon_chevron_lt_minus": 0xE011,
    "icon_chevron_rt_plus":  0xE012,
}


def to_font(p):
    """64px screen-space grid (y down) -> centred font units (y up, em box 0..1000)."""
    x, y = p
    return (500.0 + (x - 32.0) * SCALE, 500.0 - (y - 32.0) * SCALE)


def signed_area(pts):
    a = 0.0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        a += x1 * y2 - x2 * y1
    return a * 0.5


def add_poly(pen, screen_pts, hole=False):
    pts = [to_font(p) for p in screen_pts]
    area = signed_area(pts)
    if area == 0:
        return
    # outer contours positive, holes negative (TrueType non-zero winding)
    want_positive = not hole
    if (area > 0) != want_positive:
        pts.reverse()
    pen.moveTo((round(pts[0][0]), round(pts[0][1])))
    for p in pts[1:]:
        pen.lineTo((round(p[0]), round(p[1])))
    pen.closePath()


def _norm(v):
    l = math.hypot(v[0], v[1]) or 1.0
    return (v[0] / l, v[1] / l)


def stroke_poly(pts, h=HALF_STROKE):
    """Outline of a butt-capped, miter-joined polyline (2+ points)."""
    n = len(pts)
    dirs = []
    for i in range(n - 1):
        dirs.append(_norm((pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1])))
    normals = [(-d[1], d[0]) for d in dirs]

    def off(p, nm, k=1.0):
        return (p[0] + nm[0] * h * k, p[1] + nm[1] * h * k)

    left = [off(pts[0], normals[0])]
    right = [off(pts[0], normals[0], -1)]
    for i in range(1, n - 1):
        n1, n2 = normals[i - 1], normals[i]
        avg = _norm((n1[0] + n2[0], n1[1] + n2[1]))
        dot = max(0.2, avg[0] * n1[0] + avg[1] * n1[1])
        k = 1.0 / dot
        left.append(off(pts[i], avg, k))
        right.append(off(pts[i], avg, -k))
    left.append(off(pts[-1], normals[-1]))
    right.append(off(pts[-1], normals[-1], -1))
    return left + list(reversed(right))


def rot180(p):
    return (64.0 - p[0], 64.0 - p[1])


def rot90cw(p):
    return (64.0 - p[1], p[0])


def rot90ccw(p):
    return (p[1], 64.0 - p[0])


def circle(cx, cy, r, segs=24):
    return [(cx + r * math.cos(2 * math.pi * i / segs),
             cy + r * math.sin(2 * math.pi * i / segs)) for i in range(segs)]


def draw_close(pen):
    add_poly(pen, stroke_poly([(21, 21), (43, 43)]))
    add_poly(pen, stroke_poly([(43, 21), (21, 43)]))


def draw_maximize(pen):
    # original monet_maximize_arrow: diagonal to upper-right + arrow head
    add_poly(pen, stroke_poly([(22, 42), (42, 22)]))
    add_poly(pen, stroke_poly([(34, 22), (42, 22), (42, 30)]))


def draw_minimize(pen):
    add_poly(pen, stroke_poly([(42, 22), (22, 42)]))
    add_poly(pen, stroke_poly([(30, 42), (22, 42), (22, 34)]))


CHEV_UP = [(22, 39), (32, 26), (42, 39)]


def draw_chevron(pen, transform):
    add_poly(pen, stroke_poly([transform(p) for p in CHEV_UP]))


def draw_chevron_lt_minus(pen):
    # 左 V 形折线 + 内侧减号：折叠按钮；符号比折线本身加粗一档，避免小按钮上糊成一点。
    add_poly(pen, stroke_poly([(42, 46), (24, 32), (42, 18)]))
    add_poly(pen, stroke_poly([(31, 32), (41, 32)], h=2.2))


def draw_chevron_rt_plus(pen):
    # 右 V 形折线 + 内侧加号：展开按钮（与左箭头镜像，整体光学居中）。
    add_poly(pen, stroke_poly([(22, 18), (40, 32), (22, 46)]))
    add_poly(pen, stroke_poly([(23, 32), (33, 32)], h=2.2))
    add_poly(pen, stroke_poly([(28, 27), (28, 37)], h=2.2))


def tri_points(direction):
    # filled triangle, centred, 22u wide / 22u tall on the 64px grid
    pts = [(32, 21), (43, 43), (21, 43)]
    if direction == "up":
        return pts
    if direction == "down":
        return [rot180(p) for p in pts]
    if direction == "left":
        return [rot90ccw(p) for p in pts]
    return [rot90cw(p) for p in pts]


def draw_tri(pen, direction):
    add_poly(pen, tri_points(direction))


def draw_plus(pen):
    add_poly(pen, stroke_poly([(22, 32), (42, 32)]))
    add_poly(pen, stroke_poly([(32, 22), (32, 42)]))


def draw_minus(pen):
    add_poly(pen, stroke_poly([(22, 32), (42, 32)]))


def draw_panel_toggle(pen):
    # outer/inner rectangle of the 3px panel frame (path 18..33 x 21..43)
    outer = [(16.5, 19.5), (34.5, 19.5), (34.5, 44.5), (16.5, 44.5)]
    inner = [(19.5, 22.5), (31.5, 22.5), (31.5, 41.5), (19.5, 41.5)]
    add_poly(pen, outer)
    add_poly(pen, inner, hole=True)
    add_poly(pen, stroke_poly([(33, 32), (44, 32)]))
    add_poly(pen, stroke_poly([(40, 28), (44, 32), (40, 36)]))


def draw_check(pen):
    add_poly(pen, stroke_poly([(21, 33), (28, 41), (44, 22)]))


def draw_radio(pen):
    add_poly(pen, circle(32, 32, 12.5))
    add_poly(pen, circle(32, 32, 9.5), hole=True)
    add_poly(pen, circle(32, 32, 3.5, 16))


DRAW = {
    "icon_close": draw_close,
    "icon_maximize": draw_maximize,
    "icon_minimize": draw_minimize,
    "icon_chevron_up": lambda pen: draw_chevron(pen, lambda p: p),
    "icon_chevron_down": lambda pen: draw_chevron(pen, rot180),
    "icon_chevron_left": lambda pen: draw_chevron(pen, rot90ccw),
    "icon_chevron_right": lambda pen: draw_chevron(pen, rot90cw),
    "icon_tri_up": lambda pen: draw_tri(pen, "up"),
    "icon_tri_down": lambda pen: draw_tri(pen, "down"),
    "icon_tri_left": lambda pen: draw_tri(pen, "left"),
    "icon_tri_right": lambda pen: draw_tri(pen, "right"),
    "icon_plus": draw_plus,
    "icon_minus": draw_minus,
    "icon_panel_toggle": draw_panel_toggle,
    "icon_check": draw_check,
    "icon_radio": draw_radio,
    "icon_chevron_lt_minus": draw_chevron_lt_minus,
    "icon_chevron_rt_plus": draw_chevron_rt_plus,
}


def build():
    glyph_order = [".notdef"] + list(DRAW.keys())
    glyphs = {}
    metrics = {}
    pen = TTGlyphPen(None)
    glyphs[".notdef"] = pen.glyph()
    metrics[".notdef"] = (EM, 0)
    for name in DRAW:
        pen = TTGlyphPen(None)
        DRAW[name](pen)
        glyphs[name] = pen.glyph()
        metrics[name] = (EM, 0)

    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(glyph_order)
    fb.setupCharacterMap({cp: name for name, cp in CMAP.items()})
    fb.setupGlyf(glyphs)
    # hmtx left side bearing must match the glyph's xMin, otherwise FreeType shifts
    # the contour left to x=0 and the icon is no longer optically centred.
    for name in glyph_order:
        g = glyphs[name]
        g.recalcBounds(fb.font["glyf"])
        lsb = getattr(g, "xMin", 0) or 0
        metrics[name] = (EM, lsb)
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=EM, descent=0, lineGap=0)
    fb.setupNameTable({
        "familyName": "Monet Icons",
        "styleName": "Regular",
        "uniqueFontIdentifier": "MonetUI MonetIcons Regular",
        "fullName": "Monet Icons Regular",
        "psName": "MonetIcons-Regular",
        "version": "Version 1.0",
    })
    fb.setupOS2(sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0,
                sxHeight=500, sCapHeight=700)
    fb.setupPost()
    fb.setupMaxp()
    fb.save(OUT)


if __name__ == "__main__":
    build()
    print("wrote", OUT, "glyphs:", len(DRAW))