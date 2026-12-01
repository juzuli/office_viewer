#!/usr/bin/env python3
"""Spike (d): subset the Dart engine's bundled TTFs and report sizes.

Throwaway. Outputs go to the directory given as argv[2] (default: ./out), never
into the repo. Needs fontTools only (no brotli: sizes are raw TTF and gzip -9,
which approximates the deflate used inside APK/IPA assets).

    python subset.py <fonts_dir> <out_dir>
"""
import gzip
import io
import os
import sys
import time

from fontTools import subset
from fontTools.ttLib import TTFont

RANGES = {
    "Basic Latin": (0x0020, 0x007E),
    "Latin-1 Supplement": (0x00A0, 0x00FF),
    "Latin Extended-A": (0x0100, 0x017F),
    "Latin Extended-B": (0x0180, 0x024F),
    "Greek and Coptic": (0x0370, 0x03FF),
    "Cyrillic": (0x0400, 0x04FF),
    "General Punctuation": (0x2000, 0x206F),
    "Currency Symbols": (0x20A0, 0x20CF),
    "Letterlike Symbols": (0x2100, 0x214F),
    "Arrows": (0x2190, 0x21FF),
    "Mathematical Operators": (0x2200, 0x22FF),
    "Box Drawing + Blocks": (0x2500, 0x259F),
    "Geometric Shapes": (0x25A0, 0x25FF),
    "Alphabetic Presentation (fi/fl)": (0xFB00, 0xFB06),
}
UNICODES = sorted(
    {cp for lo, hi in RANGES.values() for cp in range(lo, hi + 1)}
    | {0x2022, 0x2713, 0x2714, 0x2610, 0x2611, 0x2612, 0xFFFD}
)


def gz(data: bytes) -> int:
    return len(gzip.compress(data, 9, mtime=0))


def main() -> None:
    src = sys.argv[1] if len(sys.argv) > 1 else "."
    out = sys.argv[2] if len(sys.argv) > 2 else "out"
    os.makedirs(out, exist_ok=True)
    opts = subset.Options()
    opts.hinting = False  # drop TrueType instructions
    opts.desubroutinize = False
    opts.layout_features = ["kern", "liga", "clig", "ccmp", "locl", "mark", "mkmk"]
    opts.name_IDs = [0, 1, 2, 3, 4, 6, 13, 14]  # keep license + family names
    opts.notdef_outline = True
    opts.glyph_names = False
    opts.drop_tables += ["DSIG", "FFTM", "prep", "fpgm", "cvt ", "gasp"]
    opts.legacy_kern = True

    rows = []
    t0 = time.time()
    for name in sorted(os.listdir(src)):
        if not name.endswith(".ttf"):
            continue
        raw = open(os.path.join(src, name), "rb").read()
        font = TTFont(io.BytesIO(raw))
        cmap_before = set(font.getBestCmap())
        glyphs_before = len(font.getGlyphOrder())
        sub = subset.Subsetter(opts)
        sub.populate(unicodes=UNICODES)
        sub.subset(font)
        buf = io.BytesIO()
        font.save(buf)
        data = buf.getvalue()
        open(os.path.join(out, name), "wb").write(data)
        f2 = TTFont(io.BytesIO(data))
        cmap_after = set(f2.getBestCmap())
        wanted = set(UNICODES)
        missing_in_source = wanted - cmap_before
        rows.append(
            dict(
                name=name,
                raw0=len(raw),
                gz0=gz(raw),
                raw1=len(data),
                gz1=gz(data),
                g0=glyphs_before,
                g1=len(f2.getGlyphOrder()),
                covered=len(wanted & cmap_after),
                wanted=len(wanted),
                src_missing=len(missing_in_source),
                lost=len((wanted & cmap_before) - cmap_after),
            )
        )
    t = time.time() - t0

    print(f"{'font':32s} {'raw0':>8s} {'gz0':>8s} {'raw1':>8s} {'gz1':>8s} "
          f"{'glyphs':>11s} {'cov':>9s}")
    for r in rows:
        print(f"{r['name']:32s} {r['raw0']:8d} {r['gz0']:8d} {r['raw1']:8d} "
              f"{r['gz1']:8d} {r['g0']:5d}->{r['g1']:<5d} "
              f"{r['covered']:4d}/{r['wanted']:<4d}")
    tot = lambda k: sum(r[k] for r in rows)
    print("-" * 100)
    print(f"{'TOTAL (' + str(len(rows)) + ' fonts)':32s} {tot('raw0'):8d} "
          f"{tot('gz0'):8d} {tot('raw1'):8d} {tot('gz1'):8d}")
    print(f"requested codepoints: {len(UNICODES)}; lost from fonts that had them: "
          f"{tot('lost')}; subset time {t:.1f}s")
    print(f"before: raw {tot('raw0')/1048576:.2f} MB, gzip {tot('gz0')/1048576:.2f} MB")
    print(f"after : raw {tot('raw1')/1048576:.2f} MB, gzip {tot('gz1')/1048576:.2f} MB "
          f"(threshold 1.5 MB compressed)")


if __name__ == "__main__":
    main()
