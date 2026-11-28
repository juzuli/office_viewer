#!/usr/bin/env python3
"""Dev-only: PDFs that exercise structure and text features the local
producers do not emit: page labels, named destinations (old-style /Dests and
the /Names tree), outline actions, QuadPoints links, /UserUnit, inherited
page attributes, encodings with /Differences, ToUnicode CMaps, Type0/Identity
fonts, Type3, text-state operators, form XObjects, rotated text, invisible
text. Expected values are written by hand below (ground truth by
construction) and cross-checked with PDFKit by dump_pdfkit.swift.

    python3 gen_features.py <out_dir>     # writes feat_*.pdf + feat_expected.json
"""
import json
import os
import sys
import zlib

out = sys.argv[1] if len(sys.argv) > 1 else "."
os.makedirs(out, exist_ok=True)
EXPECTED = {}


def write_pdf(name, objs, root=1, info=None, header=b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"):
    """objs: {num: bytes | (dict_bytes, stream_bytes)}"""
    buf = bytearray(header)
    offs = {}
    for n in sorted(objs):
        offs[n] = len(buf)
        o = objs[n]
        if isinstance(o, tuple):
            d, data = o
            buf += b"%d 0 obj\n<< %s /Length %d >>\nstream\n" % (n, d, len(data)) + data + b"\nendstream\nendobj\n"
        else:
            buf += b"%d 0 obj\n" % n + o + b"\nendobj\n"
    size = max(offs) + 1
    xref = len(buf)
    buf += b"xref\n0 %d\n0000000000 65535 f \n" % size
    for n in range(1, size):
        buf += (b"%010d 00000 n \n" % offs[n]) if n in offs else b"0000000000 00000 f \n"
    buf += b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (size, root, xref)
    open(os.path.join(out, name), "wb").write(bytes(buf))


def page(parent, contents, extra=b"", media=b"[0 0 612 792]", res=b""):
    return (b"<< /Type /Page /Parent %d 0 R /MediaBox %s /Contents %d 0 R %s %s >>"
            % (parent, media, contents, res, extra))


def simple_content(text, font=b"F1"):
    return (b"", ("BT /%s 18 Tf 72 700 Td (%s) Tj ET" % (font.decode(), text)).encode())


FONT = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
RES = b"/Resources << /Font << /F1 5 0 R >> >>"

# ---------------------------------------------------------------------------
# 1. Page labels
# ---------------------------------------------------------------------------
objs = {
    1: b"<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [ 0 << /S /r >> 3 << /S /D /P (A-) /St 1 >> "
       b"5 << /S /A >> 6 << /P (Cover) >> ] >> >>",
    2: b"<< /Type /Pages /Kids [10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R] /Count 7 >>",
    5: FONT,
}
for i in range(7):
    objs[10 + i] = page(2, 20 + i, res=RES)
    objs[20 + i] = simple_content("Page %d" % (i + 1))
write_pdf("feat_labels.pdf", objs)
EXPECTED["feat_labels.pdf"] = {
    "pages": 7, "labels": ["i", "ii", "iii", "A-1", "A-2", "A", "Cover"]}

# ---------------------------------------------------------------------------
# 2. Named destinations, outline actions, link kinds. Page 3 is rotated 90.
# ---------------------------------------------------------------------------
objs = {
    1: (b"<< /Type /Catalog /Pages 2 0 R /Dests << /old1 [11 0 R /XYZ 50 700 null] >> "
        b"/Names << /Dests << /Names [(chap2) [12 0 R /Fit] (sec) << /D [10 0 R /FitH 400] >> "
        b"(zoomed) [12 0 R /XYZ 100 300 2] ] >> >> /Outlines 30 0 R >>"),
    2: b"<< /Type /Pages /Kids [10 0 R 11 0 R 12 0 R] /Count 3 >>",
    5: FONT,
    10: page(2, 20, res=RES, extra=b"/Annots [40 0 R 41 0 R 42 0 R 43 0 R 44 0 R 45 0 R]"),
    11: page(2, 21, res=RES),
    12: page(2, 22, res=RES, extra=b"/Rotate 90"),
    20: simple_content("One"), 21: simple_content("Two"), 22: simple_content("Three"),
    # Outline: Intro (/Dest string -> old1) > Detail (/A GoTo array), Chapter 2 (/A GoTo name),
    # Web (/A URI)
    30: b"<< /Type /Outlines /First 31 0 R /Last 34 0 R /Count 4 >>",
    31: b"<< /Title (Intro) /Parent 30 0 R /Next 33 0 R /First 32 0 R /Last 32 0 R /Count 1 /Dest (old1) >>",
    32: b"<< /Title (Detail) /Parent 31 0 R /A << /S /GoTo /D [12 0 R /XYZ 72 600 0] >> >>",
    33: b"<< /Title (Chapter 2) /Parent 30 0 R /Prev 31 0 R /Next 34 0 R /A << /S /GoTo /D /chap2 >> >>",
    34: b"<< /Title (Web) /Parent 30 0 R /Prev 33 0 R /A << /S /URI /URI (https://example.org/x?y=1) >> >>",
    # Links on page 1
    40: b"<< /Type /Annot /Subtype /Link /Rect [72 650 200 670] /A << /S /URI /URI (https://example.com/a) >> >>",
    41: b"<< /Type /Annot /Subtype /Link /Rect [72 600 200 620] /Dest /chap2 >>",
    42: b"<< /Type /Annot /Subtype /Link /Rect [72 550 200 570] /A << /S /GoTo /D (sec) >> >>",
    43: (b"<< /Type /Annot /Subtype /Link /Rect [72 480 300 520] /QuadPoints [72 520 190 520 72 500 190 500 "
         b"190 500 300 500 190 480 300 480] /A << /S /URI /URI (https://example.com/quads) >> >>"),
    44: b"<< /Type /Annot /Subtype /Link /Rect [72 400 200 420] >>",
    45: b"<< /Type /Annot /Subtype /Link /Rect [72 350 200 370] /Dest [12 0 R /XYZ 10 20 null] >>",
}
write_pdf("feat_dests.pdf", objs)
EXPECTED["feat_dests.pdf"] = {"pages": 3, "linkCount": [5, 0, 0]}

# ---------------------------------------------------------------------------
# 3. UserUnit and inherited attributes (Rotate/CropBox on the Pages node)
# ---------------------------------------------------------------------------
objs = {
    1: b"<< /Type /Catalog /Pages 2 0 R >>",
    2: b"<< /Type /Pages /Kids [10 0 R 3 0 R] /Count 3 /MediaBox [0 0 200 100] /Rotate 90 /CropBox [10 10 190 90] >>",
    3: b"<< /Type /Pages /Parent 2 0 R /Kids [11 0 R 12 0 R] /Count 2 /Rotate 180 >>",
    5: FONT,
    10: b"<< /Type /Page /Parent 2 0 R /Contents 20 0 R /UserUnit 2 /Resources << /Font << /F1 5 0 R >> >> >>",
    11: b"<< /Type /Page /Parent 3 0 R /Contents 20 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    12: b"<< /Type /Page /Parent 3 0 R /Contents 20 0 R /Rotate -90 /MediaBox [0 0 50 300] /CropBox [0 0 500 500] /Resources << /Font << /F1 5 0 R >> >> >>",
    20: (b"", b"BT /F1 8 Tf 20 40 Td (Inherited) Tj ET"),
}
write_pdf("feat_inherit.pdf", objs)
EXPECTED["feat_inherit.pdf"] = {
    "pages": 3,
    # (width, height, rotation) after rotation. UserUnit (2 on page 1) is
    # reported separately and does not scale the size (PDFKit agrees).
    "sizes": [[80.0, 180.0, 90], [180.0, 80.0, 180], [300.0, 50.0, 270]],
}

# ---------------------------------------------------------------------------
# 4. Text features
# ---------------------------------------------------------------------------
tu_simple = (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /X def 1 begincodespacerange "
             b"<00> <FF> endcodespacerange 2 beginbfchar <01> <0058> <02> <00660069> endbfchar 1 beginbfrange "
             b"<10> <12> <0061> endbfrange endcmap end end")
tu_cid = (b"/CIDInit /ProcSet findresource begin 12 dict begin begincmap 1 begincodespacerange <0000> <FFFF> "
          b"endcodespacerange 3 beginbfchar <0001> <0048> <0002> <0069> <0003> <D83DDE00> endbfchar 1 beginbfrange "
          b"<0010> <0012> [<0041> <0042> <0043>] endbfrange endcmap end end")

objs = {
    1: b"<< /Type /Catalog /Pages 2 0 R >>",
    2: b"<< /Type /Pages /Kids [10 0 R] /Count 1 >>",
    10: (b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 20 0 R /Resources << /Font << "
         b"/F1 5 0 R /F2 6 0 R /F3 7 0 R /F4 8 0 R /F5 9 0 R >> /XObject << /Fm1 21 0 R >> >> >>"),
    # Helvetica, std14, no Widths, WinAnsi
    5: b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    # Times with Differences: 65 -> Aacute, 66 -> ntilde, 67 -> uni0416, 68 -> f_i
    6: (b"<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman /Encoding << /Type /Encoding "
        b"/BaseEncoding /WinAnsiEncoding /Differences [65 /Aacute /ntilde /uni0416 /f_i] >> >>"),
    # Type1 with ToUnicode and explicit Widths (all 500)
    7: (b"<< /Type /Font /Subtype /Type1 /BaseFont /Courier /FirstChar 1 /LastChar 18 /Widths "
        b"[600 600 600 600 600 600 600 600 600 600 600 600 600 600 600 600 600 600] /ToUnicode 22 0 R >>"),
    # Type0 Identity-H with ToUnicode and W
    8: (b"<< /Type /Font /Subtype /Type0 /BaseFont /Test /Encoding /Identity-H /DescendantFonts [30 0 R] "
        b"/ToUnicode 23 0 R >>"),
    30: (b"<< /Type /Font /Subtype /CIDFontType2 /BaseFont /Test /CIDSystemInfo << /Registry (Adobe) /Ordering "
         b"(Identity) /Supplement 0 >> /DW 500 /W [1 [700 300] 3 3 1000 16 18 600] >>"),
    # Type3: glyph a and b by Differences
    9: (b"<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] "
        b"/CharProcs << /a 24 0 R /b 25 0 R >> /Encoding << /Type /Encoding /Differences [97 /a /b] >> "
        b"/FirstChar 97 /LastChar 98 /Widths [600 800] >>"),
    22: (b"", tu_simple),
    23: (b"", tu_cid),
    24: (b"", b"600 0 0 0 600 700 d1 0 0 600 700 re f"),
    25: (b"", b"800 0 0 0 800 700 d1 0 0 800 700 re f"),
    21: (b"/Type /XObject /Subtype /Form /BBox [0 0 600 800] /Matrix [1 0 0 1 0 -100] /Resources << /Font << /F1 5 0 R >> >>",
         b"BT /F1 14 Tf 72 600 Td (Inside form) Tj ET"),
}
lines = [
    # 1: plain std14 with WinAnsi octal escapes (cafe + acute)
    b"BT /F1 18 Tf 72 740 Td (Hello, World! caf\\351) Tj ET",
    # 2: Differences -> "ÁñЖfi" followed by plain "x"
    b"BT /F2 18 Tf 72 700 Td (ABCDx) Tj ET",
    # 3: ToUnicode bfchar/bfrange: <01>->X, <02>->fi, <10..12>->abc
    b"BT /F3 18 Tf 72 660 Td <0102101112> Tj ET",
    # 4: Type0 Identity-H with ToUnicode (H, i, emoji surrogate pair) and bfrange array (ABC)
    b"BT /F4 18 Tf 72 620 Td <000100020003001000110012> Tj ET",
    # 5: Type3 glyphs a b a
    b"BT /F5 18 Tf 72 580 Td (aba) Tj ET",
    # 6: TJ with kerning and a word-gap adjustment: "AV" tight, then big gap then "after"
    b"BT /F1 18 Tf 72 540 Td [(A) 80 (V) -300 (after) ] TJ ET",
    # 7: Tc and Tw and Tz: 'a b' with word spacing; then T* with TL, then quote operators
    b"BT /F1 12 Tf 72 500 Td 2 Tc 10 Tw (a b c) Tj 0 Tc 0 Tw 14 TL T* (second line) Tj (third) ' 3 1 (fourth) \" ET",
    # 8: rotated text (90 degrees) via Tm: reads bottom-to-top
    b"BT /F1 12 Tf 0 1 -1 0 400 300 Tm (Rotated) Tj ET",
    # 9: scaled via cm + q/Q, with horizontal scaling Tz
    b"q 2 0 0 2 0 0 cm BT /F1 8 Tf 150 100 Td 50 Tz (Scaled) Tj ET Q",
    # 10: invisible text (render mode 3) must still be extracted
    b"BT /F1 12 Tf 3 Tr 72 60 Td (Invisible OCR) Tj 0 Tr ET",
    # 11: Form XObject
    b"/Fm1 Do",
    # 12: text far off the page must be dropped
    b"BT /F1 12 Tf 1500 700 Td (Offpage) Tj ET",
    # 13: a literal containing parentheses and escapes
    b"BT /F1 12 Tf 300 740 Td (par\\(en\\)s \\\\ ok) Tj ET",
]
objs[20] = (b"", b"\n".join(lines))
write_pdf("feat_text.pdf", objs)
EXPECTED["feat_text.pdf"] = {
    "pages": 1,
    # Reading order is content-stream order; lines are baselines.
    "lines": [
        "Hello, World! café",
        "ÁñЖfix",
        "Xfiabc",
        "Hi\U0001F600ABC",
        "aba",
        "AV after",
        "a b c",
        "second line",
        "third",
        "fourth",
        "Rotated",
        "Scaled",
        "Invisible OCR",
        "Inside form",
        "par(en)s \\ ok",
    ],
}

json.dump(EXPECTED, open(os.path.join(out, "feat_expected.json"), "w"), indent=1, ensure_ascii=False, sort_keys=True)
print("wrote feat_*.pdf")
