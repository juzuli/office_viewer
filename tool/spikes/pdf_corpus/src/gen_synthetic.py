#!/usr/bin/env python3
"""Synthetic PDFs that exercise structure features local producers (Chrome,
Quartz) do not emit: xref streams (+PNG predictors), object streams, hybrid
files, incremental updates, nested/inherited page trees, damaged files.
Pure stdlib, no network, no external content.

    python3 gen_synthetic.py <out_dir>   # also writes <out_dir>/synthetic_expected.json
"""
import json
import os
import sys
import zlib

out = sys.argv[1] if len(sys.argv) > 1 else "synthetic"
os.makedirs(out, exist_ok=True)
EXPECTED = {}


def num(v):
    return str(int(v)) if float(v).is_integer() else ("%.3f" % v).rstrip("0")


def arr(box):
    return "[" + " ".join(num(v) for v in box) + "]"


class Pdf:
    def __init__(self, header=b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n", prefix=b""):
        self.buf = bytearray(prefix + header)
        self.base = len(prefix)  # offsets are relative to the header
        self.offsets = {}

    def tell(self):
        return len(self.buf) - self.base

    def obj(self, n, body, gen=0):
        self.offsets[n] = (self.tell(), gen)
        if isinstance(body, str):
            body = body.encode("latin-1")
        self.buf += f"{n} {gen} obj\n".encode() + body + b"\nendobj\n"

    def stream(self, n, extra, data, flate=False):
        if flate:
            data = zlib.compress(data, 9)
            extra += " /Filter /FlateDecode"
        self.obj(n, f"<< {extra} /Length {len(data)} >>\nstream\n".encode() + data + b"\nendstream")

    def classic_xref(self, entries, root, size, prev=None, xrefstm=None, bad_startxref=False):
        """entries: {num: (offset, gen)}; writes contiguous subsections."""
        pos = self.tell()
        nums = sorted(entries)
        sections, cur = [], []
        for n in nums:
            if cur and n != cur[-1] + 1:
                sections.append(cur)
                cur = []
            cur.append(n)
        if cur:
            sections.append(cur)
        s = b"xref\n"
        if 0 not in entries and prev is None:
            s += b"0 1\n0000000000 65535 f \n"
        for sec in sections:
            s += f"{sec[0]} {len(sec)}\n".encode()
            for n in sec:
                off, gen = entries[n]
                s += f"{off:010d} {gen:05d} n \n".encode()
        tr = f"<< /Size {size} /Root {root} 0 R"
        if prev is not None:
            tr += f" /Prev {prev}"
        if xrefstm is not None:
            tr += f" /XRefStm {xrefstm}"
        tr += " >>"
        s += f"trailer\n{tr}\nstartxref\n{12345 if bad_startxref else pos}\n%%EOF\n".encode()
        self.buf += s
        return pos

    def xref_stream(self, n, entries, root, size, widths=(1, 4, 2), predictor=False, prev=None):
        """entries: {num: (type, f2, f3)}. Appends the xref stream object n."""
        pos = self.tell()
        entries = dict(entries)
        entries[n] = (1, pos, 0)
        if prev is None:
            entries.setdefault(0, (0, 0, 255))
        nums = sorted(entries)
        index, cur = [], [nums[0]]
        for k in nums[1:]:
            if k == cur[-1] + 1:
                cur.append(k)
            else:
                index += [cur[0], len(cur)]
                cur = [k]
        index += [cur[0], len(cur)]
        rows = []
        for k in nums:
            t, a, b = entries[k]
            row = b""
            for val, wd in zip((t, a, b), widths):
                row += val.to_bytes(wd, "big")
            rows.append(row)
        extra = ""
        if predictor:
            cols = sum(widths)
            data, prev_row = b"", bytes(cols)
            for r in rows:
                data += b"\x02" + bytes((x - y) & 255 for x, y in zip(r, prev_row))
                prev_row = r
            extra = f" /DecodeParms << /Predictor 12 /Columns {cols} >>"
        else:
            data = b"".join(rows)
        comp = zlib.compress(data, 9)
        d = (f"<< /Type /XRef /Size {size} /W [{' '.join(map(str, widths))}] "
             f"/Index [{' '.join(map(str, index))}] /Root {root} 0 R /Filter /FlateDecode{extra} "
             f"/Length {len(comp)}")
        if prev is not None:
            d += f" /Prev {prev}"
        d += " >>"
        self.offsets[n] = (pos, 0)
        self.buf += f"{n} 0 obj\n{d}\nstream\n".encode() + comp + b"\nendstream\nendobj\n"
        self.buf += f"startxref\n{pos}\n%%EOF\n".encode()
        return pos


def objstm(members):
    """members: [(num, bytes)] -> (stream_data, first, n)"""
    head, body = "", b""
    for n, b in members:
        head += f"{n} {len(body)} "
        body += b + b"\n"
    h = head.encode()
    return h + body, len(h), len(members)


def font(p, n):
    p.obj(n, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")


def content(p, n, label):
    p.stream(n, "", f"BT /F1 24 Tf 40 200 Td ({label}) Tj ET".encode(), flate=False)


def page_dict(parent, contents, fontn, box=None, rot=None):
    s = f"<< /Type /Page /Parent {parent} 0 R"
    if box is not None:
        s += f" /MediaBox {box if isinstance(box, str) else arr(box)}"
    if rot is not None:
        s += f" /Rotate {rot}"
    s += f" /Contents {contents} 0 R /Resources << /Font << /F1 {fontn} 0 R >> >> >>"
    return s


def norm_box(b):
    x0, y0, x1, y1 = b
    return [min(x0, x1), min(y0, y1), max(x0, x1), max(y0, y1)]


def record(name, data, pages, **extra):
    with open(os.path.join(out, name), "wb") as f:
        f.write(data)
    EXPECTED[name] = {"pages": len(pages),
                      "mediaBoxes": [norm_box(b) for b, _ in pages],
                      "rotations": [r % 360 for _, r in pages], **extra}


LETTER, A4, SQ = [0, 0, 612, 792], [0, 0, 595, 842], [0, 0, 300, 300]


def plain_entries(p, exclude=()):
    return {k: (1, v[0], v[1]) for k, v in p.offsets.items() if k not in exclude}


# ------------------------------------------------------------ xref stream
def xrefstream_flat(name, predictor):
    p = Pdf()
    font(p, 3)
    boxes = [LETTER, A4, SQ, LETTER, A4]
    p.obj(1, "<< /Type /Catalog /Pages 2 0 R >>")
    p.obj(2, f"<< /Type /Pages /Kids [{' '.join(f'{10 + 2 * i} 0 R' for i in range(5))}] /Count 5 >>")
    for i, b in enumerate(boxes):
        content(p, 11 + 2 * i, f"{name} p{i + 1}")
        p.obj(10 + 2 * i, page_dict(2, 11 + 2 * i, 3, b))
    p.xref_stream(30, plain_entries(p), 1, 31, predictor=predictor)
    record(name, bytes(p.buf), [(b, 0) for b in boxes],
           features=["xref-stream"] + (["png-predictor"] if predictor else []))


xrefstream_flat("synth_xrefstream_basic.pdf", False)
xrefstream_flat("synth_xrefstream_predictor.pdf", True)


# ------------------------------------------------------------ object streams
def objstm_pages(name, tree):
    """tree=False: flat; True: nested + inherited attrs. All dict objects in an ObjStm."""
    p = Pdf()
    font(p, 3)
    members, expected = [], []
    if not tree:
        boxes = [LETTER, A4, SQ, LETTER, LETTER, A4, SQ]
        members.append((1, b"<< /Type /Catalog /Pages 2 0 R >>"))
        kids = " ".join(f"{10 + 2 * i} 0 R" for i in range(7))
        members.append((2, f"<< /Type /Pages /Kids [{kids}] /Count 7 >>".encode()))
        for i, b in enumerate(boxes):
            content(p, 11 + 2 * i, f"{name} p{i + 1}")
            members.append((10 + 2 * i, page_dict(2, 11 + 2 * i, 3, b).encode()))
            expected.append((b, 0))
    else:
        members.append((1, b"<< /Type /Catalog /Pages 2 0 R >>"))
        members.append((2, b"<< /Type /Pages /Kids [4 0 R 5 0 R 6 0 R] /Count 12 /MediaBox [0 0 595 842] /Rotate 90 >>"))
        members.append((4, b"<< /Type /Pages /Parent 2 0 R /Kids [20 0 R 22 0 R 24 0 R 26 0 R] /Count 4 >>"))
        members.append((5, b"<< /Type /Pages /Parent 2 0 R /Kids [28 0 R 30 0 R 32 0 R] /Count 3 /MediaBox [0 0 612 792] >>"))
        members.append((6, b"<< /Type /Pages /Parent 2 0 R /Kids [7 0 R 8 0 R] /Count 5 /Rotate 180 >>"))
        members.append((7, b"<< /Type /Pages /Parent 6 0 R /Kids [34 0 R 36 0 R] /Count 2 >>"))
        members.append((8, b"<< /Type /Pages /Parent 6 0 R /Kids [38 0 R 40 0 R 42 0 R] /Count 3 /MediaBox [0 0 300 300] >>"))
        spec = [  # (obj, parent, own box, own rot, effective box, effective rot)
            (20, 4, None, None, [0, 0, 595, 842], 90), (22, 4, None, 0, [0, 0, 595, 842], 0),
            (24, 4, SQ, None, SQ, 90), (26, 4, None, 270, [0, 0, 595, 842], 270),
            (28, 5, None, None, LETTER, 90), (30, 5, A4, 90, A4, 90), (32, 5, None, None, LETTER, 90),
            (34, 7, None, None, [0, 0, 595, 842], 180), (36, 7, LETTER, None, LETTER, 180),
            (38, 8, None, None, SQ, 180), (40, 8, None, 0, SQ, 0), (42, 8, A4, None, A4, 180),
        ]
        for o, par, box, rot, ebox, erot in spec:
            content(p, o + 1, f"{name} obj{o}")
            members.append((o, page_dict(par, o + 1, 3, box, rot).encode()))
            expected.append((ebox, erot))
    data, first, n = objstm(members)
    p.stream(60, f"/Type /ObjStm /N {n} /First {first}", data, flate=True)
    ent = plain_entries(p)
    for idx, (mn, _) in enumerate(members):
        ent[mn] = (2, 60, idx)
    p.xref_stream(70, ent, 1, 71, predictor=tree)
    record(name, bytes(p.buf), expected,
           features=["object-stream", "xref-stream"] + (["nested-tree", "inherited-attrs", "png-predictor"] if tree else []))


objstm_pages("synth_objstm_pages.pdf", False)
objstm_pages("synth_nested_tree_objstm.pdf", True)


# ------------------------------------------------------------ nested tree, classic xref
def nested_classic():
    p = Pdf()
    font(p, 3)
    p.obj(1, "<< /Type /Catalog /Pages 2 0 R >>")
    p.obj(2, "<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 5 /MediaBox [0 0 595 842] /Rotate 90 >>")
    p.obj(4, "<< /Type /Pages /Parent 2 0 R /Kids [10 0 R 12 0 R] /Count 2 >>")
    p.obj(5, "<< /Type /Pages /Parent 2 0 R /Kids [14 0 R 16 0 R 18 0 R] /Count 3 /Rotate 0 /MediaBox [0 0 612 792] >>")
    spec = [(10, 4, None, None, [0, 0, 595, 842], 90), (12, 4, SQ, 450, SQ, 90),
            (14, 5, None, None, LETTER, 0), (16, 5, None, -90, LETTER, 270), (18, 5, A4, 180, A4, 180)]
    exp = []
    for o, par, box, rot, eb, er in spec:
        content(p, o + 1, f"nested {o}")
        p.obj(o, page_dict(par, o + 1, 3, box, rot))
        exp.append((eb, er))
    p.classic_xref(p.offsets, 1, 20)
    record("synth_nested_tree_classic.pdf", bytes(p.buf), exp,
           features=["nested-tree", "inherited-attrs", "rotate-normalise"])


nested_classic()


# ------------------------------------------------------------ hybrid-reference file
def hybrid():
    p = Pdf()
    font(p, 3)
    boxes = [LETTER, A4, SQ, LETTER]
    members = [(1, b"<< /Type /Catalog /Pages 2 0 R >>"),
               (2, f"<< /Type /Pages /Kids [{' '.join(f'{10 + 2 * i} 0 R' for i in range(4))}] /Count 4 >>".encode())]
    exp = []
    for i, b in enumerate(boxes):
        content(p, 11 + 2 * i, f"hybrid p{i + 1}")
        members.append((10 + 2 * i, page_dict(2, 11 + 2 * i, 3, b).encode()))
        exp.append((b, 0))
    data, first, n = objstm(members)
    p.stream(60, f"/Type /ObjStm /N {n} /First {first}", data, flate=True)
    # The xref stream (object 70) lists the compressed objects (Catalog, Pages, pages);
    # the classic table lists the rest and points at the stream with /XRefStm.
    ent = {mn: (2, 60, idx) for idx, (mn, _) in enumerate(members)}
    ks = sorted(ent)
    index, run = [], [ks[0]]
    for k in ks[1:]:
        if k == run[-1] + 1:
            run.append(k)
        else:
            index += [run[0], len(run)]
            run = [k]
    index += [run[0], len(run)]
    rows = b"".join(bytes([t]) + a.to_bytes(4, "big") + b.to_bytes(2, "big") for t, a, b in [ent[k] for k in ks])
    comp = zlib.compress(rows, 9)
    xs_pos = p.tell()
    p.offsets[70] = (xs_pos, 0)
    p.buf += (f"70 0 obj\n<< /Type /XRef /Size 71 /W [1 4 2] /Index [{' '.join(map(str, index))}] "
              f"/Filter /FlateDecode /Length {len(comp)} >>\nstream\n").encode() + comp + b"\nendstream\nendobj\n"
    p.classic_xref(dict(p.offsets), 1, 71, xrefstm=xs_pos)
    record("synth_hybrid_xrefstm.pdf", bytes(p.buf), exp, features=["hybrid-xrefstm", "object-stream"])


hybrid()


# ------------------------------------------------------------ incremental updates
def base_classic(n_pages, boxes):
    p = Pdf()
    font(p, 3)
    p.obj(1, "<< /Type /Catalog /Pages 2 0 R >>")
    p.obj(2, f"<< /Type /Pages /Kids [{' '.join(f'{10 + 2 * i} 0 R' for i in range(n_pages))}] /Count {n_pages} >>")
    for i in range(n_pages):
        content(p, 11 + 2 * i, f"incr base p{i + 1}")
        p.obj(10 + 2 * i, page_dict(2, 11 + 2 * i, 3, boxes[i]))
    prev = p.classic_xref(p.offsets, 1, 30)
    return p, prev


def inc_add_page():
    boxes = [LETTER, A4, SQ]
    p, prev = base_classic(3, boxes)
    p.offsets = {}
    content(p, 41, "incr added page")
    p.obj(40, page_dict(2, 41, 3, [0, 0, 400, 500]))
    p.obj(2, "<< /Type /Pages /Kids [10 0 R 12 0 R 14 0 R 40 0 R] /Count 4 >>")
    p.classic_xref(p.offsets, 1, 42, prev=prev)
    record("synth_incremental_addpage.pdf", bytes(p.buf),
           [(b, 0) for b in boxes] + [([0, 0, 400, 500], 0)], features=["incremental-update", "xref-prev"])


def inc_chain():
    boxes = [LETTER, A4]
    p, prev = base_classic(2, boxes)
    p.offsets = {}
    p.obj(10, page_dict(2, 11, 3, [0, 0, 500, 700], 270))  # rev 2: rotate + new box on page 1
    prev = p.classic_xref(p.offsets, 1, 30, prev=prev)
    p.offsets = {}
    content(p, 51, "chain added")  # rev 3: add a page, rotate page 2
    p.obj(50, page_dict(2, 51, 3, SQ, 90))
    p.obj(12, page_dict(2, 13, 3, A4, 180))
    p.obj(2, "<< /Type /Pages /Kids [10 0 R 12 0 R 50 0 R] /Count 3 >>")
    p.classic_xref(p.offsets, 1, 52, prev=prev)
    record("synth_incremental_chain3.pdf", bytes(p.buf), [([0, 0, 500, 700], 270), (A4, 180), (SQ, 90)],
           features=["incremental-update", "xref-prev", "3-revisions"])


def inc_xrefstream():
    p = Pdf()
    font(p, 3)
    members = [(1, b"<< /Type /Catalog /Pages 2 0 R >>"),
               (2, b"<< /Type /Pages /Kids [10 0 R 12 0 R] /Count 2 >>")]
    for i, b in enumerate([LETTER, A4]):
        content(p, 11 + 2 * i, f"incr xs p{i + 1}")
        members.append((10 + 2 * i, page_dict(2, 11 + 2 * i, 3, b).encode()))
    data, first, n = objstm(members)
    p.stream(60, f"/Type /ObjStm /N {n} /First {first}", data, flate=True)
    ent = plain_entries(p)
    for idx, (mn, _) in enumerate(members):
        ent[mn] = (2, 60, idx)
    prev = p.xref_stream(70, ent, 1, 80)
    p.offsets = {}
    content(p, 21, "incr xs added")
    p.obj(20, page_dict(2, 21, 3, SQ, 90))
    p.obj(2, "<< /Type /Pages /Kids [10 0 R 12 0 R 20 0 R] /Count 3 >>")
    p.xref_stream(71, plain_entries(p), 1, 80, prev=prev)
    record("synth_incremental_xrefstream.pdf", bytes(p.buf), [(LETTER, 0), (A4, 0), (SQ, 90)],
           features=["incremental-update", "xref-stream", "object-stream", "xref-prev"])


inc_add_page()
inc_chain()
inc_xrefstream()


# ------------------------------------------------------------ damaged / odd files
def classic_simple(boxes, prefix=b""):
    p = Pdf(prefix=prefix)
    font(p, 3)
    p.obj(1, "<< /Type /Catalog /Pages 2 0 R >>")
    kids = " ".join(f"{10 + 2 * i} 0 R" for i in range(len(boxes)))
    p.obj(2, f"<< /Type /Pages /Kids [{kids}] /Count {len(boxes)} >>")
    for i, b in enumerate(boxes):
        content(p, 11 + 2 * i, f"damaged p{i + 1}")
        p.obj(10 + 2 * i, page_dict(2, 11 + 2 * i, 3, b))
    return p


p = classic_simple([LETTER, A4, SQ])
p.classic_xref(p.offsets, 1, 20, bad_startxref=True)
record("synth_repair_bad_startxref.pdf", bytes(p.buf), [(b, 0) for b in [LETTER, A4, SQ]],
       features=["needs-repair", "bad-startxref"])

p = classic_simple([LETTER, A4, SQ, LETTER])
record("synth_repair_truncated.pdf", bytes(p.buf), [(b, 0) for b in [LETTER, A4, SQ, LETTER]],
       features=["needs-repair", "no-xref-no-trailer"])

p = classic_simple([LETTER, A4], prefix=b"JUNKJUNK\n" * 80)
p.classic_xref(p.offsets, 1, 20)
record("synth_junk_prefix.pdf", bytes(p.buf), [(LETTER, 0), (A4, 0)], features=["header-offset", "junk-prefix-720B"])

# Indirect MediaBox, reversed corners, reals, negative/oversized /Rotate, gen>0, multi-subsection xref.
p = Pdf()
font(p, 3)
p.obj(1, "<< /Type /Catalog /Pages 2 0 R >>")
p.obj(2, "<< /Type /Pages /Kids [10 0 R 12 0 R 14 0 R] /Count 3 >>")
p.obj(5, "[0 0 612.0 792.0]")
p.obj(6, "[595.276 841.89 0 0]", gen=1)
for o, box, rot in [(10, "5 0 R", None), (12, "6 1 R", -90), (14, "[ 0 0 200.5 300.25 ]", 810)]:
    content(p, o + 1, f"odd {o}")
    p.obj(o, page_dict(2, o + 1, 3, box, rot))
p.classic_xref(p.offsets, 1, 20)
record("synth_indirect_box_odd_rotate.pdf", bytes(p.buf),
       [([0, 0, 612, 792], 0), ([0, 0, 595.276, 841.89], 270), ([0, 0, 200.5, 300.25], 90)],
       features=["indirect-mediabox", "reversed-box", "rotate-normalise", "gen>0", "multi-subsection-xref"])

with open(os.path.join(out, "synthetic_expected.json"), "w") as f:
    json.dump(EXPECTED, f, indent=1, sort_keys=True)
print("wrote", len(EXPECTED), "synthetic PDFs to", out)
