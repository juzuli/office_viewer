#!/usr/bin/env python3
"""Builds the bundled Office fonts: subset, unhinted and renamed.

Maintainer-only (not published, not run in CI). The output is committed to
`assets/fonts/`; see `tool/fonts/README.md` for how to run it and why.

    python tool/fonts/build_fonts.py --src <dir with the 20 upstream TTFs>

Needs fontTools only (`pip install fonttools`).
"""
import argparse
import gzip
import hashlib
import io
import os
import shutil
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))

# upstream file prefix -> (new family, new file prefix, role)
FAMILIES = {
    "LiberationSans": ("OV Sans", "OVSans", "Arial / Helvetica metrics"),
    "LiberationSerif": ("OV Serif", "OVSerif", "Times New Roman metrics"),
    "LiberationMono": ("OV Mono", "OVMono", "Courier New metrics"),
    "Carlito": ("OV Humanist Metric", "OVHumanistMetric", "Calibri metrics"),
    "Caladea": ("OV Caladea Metric", "OVCaladeaMetric", "Cambria metrics"),
}
STYLES = {
    # file suffix -> (subfamily, bold, italic)
    "Regular": ("Regular", False, False),
    "Bold": ("Bold", True, False),
    "Italic": ("Italic", False, True),
    "BoldItalic": ("Bold Italic", True, True),
}

# OFL Reserved Font Names that must not survive in a modified version.
RESERVED = ("liberation", "arimo", "tinos", "cousine", "carlito")

RANGES = [
    (0x0020, 0x007E),  # Basic Latin
    (0x00A0, 0x00FF),  # Latin-1 Supplement
    (0x0100, 0x017F),  # Latin Extended-A
    (0x0180, 0x024F),  # Latin Extended-B
    (0x0370, 0x03FF),  # Greek and Coptic
    (0x0400, 0x04FF),  # Cyrillic
    (0x2000, 0x206F),  # General Punctuation
    (0x20A0, 0x20CF),  # Currency Symbols
    (0x2100, 0x214F),  # Letterlike Symbols
    (0x2190, 0x21FF),  # Arrows
    (0x2200, 0x22FF),  # Mathematical Operators
    (0x2500, 0x259F),  # Box Drawing + Block Elements
    (0x25A0, 0x25FF),  # Geometric Shapes
    (0xFB00, 0xFB06),  # fi / fl ligatures
]
EXTRA = [0x2022, 0x2713, 0x2714, 0x2610, 0x2611, 0x2612, 0xFFFD]
UNICODES = sorted({cp for lo, hi in RANGES for cp in range(lo, hi + 1)} | set(EXTRA))


def sha256(path_or_bytes):
    h = hashlib.sha256()
    if isinstance(path_or_bytes, bytes):
        h.update(path_or_bytes)
    else:
        with open(path_or_bytes, "rb") as f:
            h.update(f.read())
    return h.hexdigest()


def make_options():
    opts = subset.Options()
    opts.hinting = False  # drop TrueType instructions
    opts.desubroutinize = False
    opts.layout_features = ["kern", "liga", "clig", "ccmp", "locl", "mark", "mkmk"]
    # copyright (0), licence (13, 14) and the family names we rewrite below.
    opts.name_IDs = [0, 1, 2, 3, 4, 6, 13, 14]
    opts.notdef_outline = True
    opts.glyph_names = False
    opts.drop_tables += ["DSIG", "FFTM", "prep", "fpgm", "cvt ", "gasp"]
    # GPOS carries the kerning HarfBuzz applies; the legacy TrueType `kern`
    # table is then never read, so it is dropped (False drops it only where
    # GPOS exists).
    opts.legacy_kern = False
    return opts


def rename(font, family, file_prefix, style_key):
    subfamily, bold, italic = STYLES[style_key]
    full = family if subfamily == "Regular" else f"{family} {subfamily}"
    postscript = f"{file_prefix}-{style_key}"
    unique = f"{postscript};{family}"
    name = font["name"]
    # Replace the identifying names on every platform record; drop the
    # typographic/WWS ones (16, 17, 21, 22) so nothing keeps the old family.
    for nid in (16, 17, 21, 22):
        name.removeNames(nameID=nid)
    for rec in list(name.names):
        if rec.nameID == 1:
            rec.string = family
        elif rec.nameID == 2:
            rec.string = subfamily
        elif rec.nameID == 3:
            rec.string = unique
        elif rec.nameID == 4:
            rec.string = full
        elif rec.nameID == 6:
            rec.string = postscript
    # keep style linking consistent (RIBBI)
    os2 = font["OS/2"]
    sel = os2.fsSelection & ~0b1100001  # clear italic(0), bold(5), regular(6)
    if italic:
        sel |= 0b1
    if bold:
        sel |= 0b100000
    if not italic and not bold:
        sel |= 0b1000000
    os2.fsSelection = sel
    os2.usWeightClass = 700 if bold else 400
    head = font["head"]
    head.macStyle = (1 if bold else 0) | (2 if italic else 0)


def check_no_reserved(font, label):
    for rec in font["name"].names:
        if rec.nameID in (1, 2, 3, 4, 6, 16, 17):
            text = str(rec).lower()
            for r in RESERVED:
                if r in text:
                    raise SystemExit(f"{label}: reserved name '{r}' left in nameID {rec.nameID}: {rec}")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--src", required=True, help="directory with the upstream TTFs")
    ap.add_argument("--out", default=os.path.join(REPO, "assets", "fonts"))
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    for f in os.listdir(args.out):
        if f.endswith(".ttf"):
            os.remove(os.path.join(args.out, f))

    rows = []
    total_raw = total_gz = 0
    for up_prefix, (family, prefix, role) in FAMILIES.items():
        for style_key in STYLES:
            src_path = os.path.join(args.src, f"{up_prefix}-{style_key}.ttf")
            if not os.path.exists(src_path):
                raise SystemExit(f"missing upstream font: {src_path}")
            raw = open(src_path, "rb").read()
            font = TTFont(io.BytesIO(raw))
            sub = subset.Subsetter(make_options())
            sub.populate(unicodes=UNICODES)
            sub.subset(font)
            rename(font, family, prefix, style_key)
            check_no_reserved(font, os.path.basename(src_path))
            buf = io.BytesIO()
            font.save(buf)
            data = buf.getvalue()
            out_name = f"{prefix}-{style_key}.ttf"
            with open(os.path.join(args.out, out_name), "wb") as f:
                f.write(data)
            gz = len(gzip.compress(data, 9, mtime=0))
            total_raw += len(data)
            total_gz += gz
            rows.append((out_name, os.path.basename(src_path), sha256(raw), len(raw),
                         sha256(data), len(data), gz, role))

    shutil.copyfile(os.path.join(HERE, "OFL.txt"), os.path.join(args.out, "OFL.txt"))
    write_provenance(args.out, rows, total_raw, total_gz)
    print(f"{len(rows)} fonts: {total_raw} bytes raw, {total_gz} bytes gzip -9 "
          f"({total_gz / 1048576:.2f} MiB; budget 1.5 MB)")


def write_provenance(out, rows, total_raw, total_gz):
    lines = [
        "# Bundled font provenance",
        "",
        "Generated by `tool/fonts/build_fonts.py`; do not edit by hand.",
        "",
        "All files are **modified versions** of SIL OFL 1.1 fonts (see `OFL.txt`):",
        "subset to Latin, Latin Extended-A/B, Greek, Cyrillic, general punctuation,",
        "currency, letterlike, arrows, maths, box drawing and geometric symbols;",
        "TrueType hinting dropped; layout features limited to `kern liga clig ccmp locl mark mkmk`; the legacy `kern` table dropped where `GPOS` kerns;",
        "and **renamed**, because the OFL Reserved Font Names (\"Liberation\", \"Arimo\",",
        "\"Tinos\", \"Cousine\", \"Carlito\") may not be used by a modified version",
        "(the Carlito derivative is therefore named \"OV Humanist Metric\", not \"... Carlito ...\").",
        "The copyright and licence name records of the originals are kept.",
        "",
        "| Bundled family | Derived from | Upstream | Copyright (from the font) | Licence |",
        "|---|---|---|---|---|",
        "| OV Sans | Liberation Sans 2.1.5 | https://github.com/liberationfonts/liberation-fonts | Digitized data copyright (c) 2010 Google Corporation; Copyright (c) 2012 Red Hat, Inc. | SIL OFL 1.1 |",
        "| OV Serif | Liberation Serif 2.1.5 | same | same | SIL OFL 1.1 |",
        "| OV Mono | Liberation Mono 2.1.5 | same | same | SIL OFL 1.1 |",
        "| OV Humanist Metric | Carlito 1.104 | https://github.com/googlefonts/carlito | Copyright 2013 The Carlito Project Authors | SIL OFL 1.1 |",
        "| OV Caladea Metric | Caladea 1.001 | https://github.com/huertatipografica/Caladea | Copyright 2012 The Caladea Project Authors | SIL OFL 1.1 as embedded in the files and as recorded in this repository; **upstream licence to confirm** (some mirrors list Apache-2.0) |",
        "",
        "Metric roles: OV Sans = Arial/Helvetica, OV Serif = Times New Roman, OV Mono = Courier New,",
        "OV Humanist Metric = Calibri, OV Caladea Metric = Cambria.",
        "",
        "## Files",
        "",
        "| Output | From | Source SHA-256 | Source bytes | Output SHA-256 | Output bytes | gzip -9 bytes |",
        "|---|---|---|---:|---|---:|---:|",
    ]
    for name, src, ssha, sbytes, osha, obytes, gz, _ in rows:
        lines.append(f"| {name} | {src} | `{ssha[:16]}…` | {sbytes} | `{osha[:16]}…` | {obytes} | {gz} |")
    lines += [
        "",
        f"Total: {total_raw} bytes raw, {total_gz} bytes gzip -9 ({total_gz / 1048576:.2f} MiB).",
        "",
    ]
    with open(os.path.join(out, "PROVENANCE.md"), "w") as f:
        f.write("\n".join(lines))


if __name__ == "__main__":
    sys.exit(main())
