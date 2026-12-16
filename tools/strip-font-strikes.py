#!/usr/bin/env python3
"""Strip unused embedded bitmap strikes from Pingfangpixel.ttf and drop post glyph names.

Pingfangpixel carries embedded 1-bit bitmap strikes for ppem 8..24 (bdat/bloc, ~16.3 MB)
plus vector outlines (glyf). Media:FontFor only routes sizes <= 14 to this font, so the
15..24 strikes are never requested; post format 3 also drops ~0.5 MB of glyph names that
FreeType/WoW do not need. Glyph outlines / cmap coverage are untouched.
"""
from fontTools.ttLib import TTFont
import os, sys

MAX_PPEM = 14
path = sys.argv[1] if len(sys.argv) > 1 else os.path.join("Assets", "Fonts", "Pingfangpixel.ttf")
f = TTFont(path)
if "bloc" not in f or "bdat" not in f:
    print("no embedded bitmap strikes; nothing to do")
    sys.exit(0)
bloc = f["bloc"]
bdat = f["bdat"]
# bdat.strikeData is a parallel positional list to bloc.strikes: compute indices BEFORE replacing.
kept_idx = [i for i, s in enumerate(bloc.strikes) if s.bitmapSizeTable.ppemY <= MAX_PPEM]
keep = [bloc.strikes[i] for i in kept_idx]
drop = len(bloc.strikes) - len(keep)
bloc.strikes = keep
bloc.numSizes = len(keep)
bdat.strikeData = [bdat.strikeData[i] for i in kept_idx]
if "post" in f:
    f["post"].formatType = 3.0
f.save(path)
print(f"{path}: dropped {drop} strikes (> {MAX_PPEM}ppem), kept {[s.bitmapSizeTable.ppemY for s in keep]}, size {os.path.getsize(path)} bytes")

