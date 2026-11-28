#!/usr/bin/env python3
"""Writes the local HTML sources (no network, no external assets) that headless
Chrome prints to PDF. Run: python3 make_html.py <out_dir>"""
import base64, os, struct, sys, zlib

out = sys.argv[1] if len(sys.argv) > 1 else "html"
os.makedirs(out, exist_ok=True)

LOREM = ("Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod "
         "tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, "
         "quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo "
         "consequat. Duis aute irure dolor in reprehenderit in voluptate velit esse "
         "cillum dolore eu fugiat nulla pariatur. ")


def w(name, body, head=""):
    with open(os.path.join(out, name), "w", encoding="utf-8") as f:
        f.write(f"<!doctype html><html><head><meta charset='utf-8'>{head}</head>"
                f"<body>{body}</body></html>")


def png(width, height, fn):
    raw = b"".join(b"\x00" + b"".join(bytes(fn(x, y)) for x in range(width)) for y in range(height))
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


# 1. multi-page prose (12 pages)
paras = "".join(f"<h2>Section {i}</h2><p>{LOREM * 6}</p>" for i in range(1, 25))
w("chrome_multipage.html", paras, "<style>body{font:12pt serif;margin:0} h2{break-before:page}</style>")

# 2. CJK + mixed scripts
cjk = ("<h1>文档查看器 / ドキュメントビューア / 문서 뷰어</h1>"
       "<p>这是一个用于测试中日韩字符渲染的段落。日本語のテキストも含まれています。한국어 문장도 포함되어 있습니다。</p>" * 8
       + "<p>Ελληνικά, Кириллица, עברית, العربية, ไทย — mixed scripts.</p>" * 4)
w("chrome_cjk.html", cjk, "<style>body{font:14pt sans-serif}</style>")

# 3. tables
rows = "".join("<tr>" + "".join(f"<td>R{r}C{c} {LOREM[:20]}</td>" for c in range(1, 7)) + "</tr>" for r in range(1, 140))
w("chrome_tables.html", f"<table border='1' style='border-collapse:collapse;width:100%'>{rows}</table>",
  "<style>body{font:9pt sans-serif} td{padding:2px 4px}</style>")

# 4. images (PNG data URIs) + inline SVG
g = png(160, 120, lambda x, y: (x * 255 // 160, y * 255 // 120, 128))
b = png(64, 64, lambda x, y: (255, 255, 255) if (x // 8 + y // 8) % 2 else (0, 0, 0))
img = (f"<h1>Images</h1><img src='data:image/png;base64,{base64.b64encode(g).decode()}' width=320>"
       f"<img src='data:image/png;base64,{base64.b64encode(b).decode()}' width=128>"
       "<svg width='300' height='120'><circle cx='60' cy='60' r='50' fill='tomato'/>"
       "<rect x='130' y='20' width='140' height='80' fill='steelblue' stroke='black'/></svg>"
       + f"<p>{LOREM}</p>" * 6)
w("chrome_images.html", img, "<style>body{font:12pt sans-serif}</style>")

# 5. links + anchors (+ headings for the outline)
links = "<h1 id='top'>Links</h1>" + "".join(
    f"<h2 id='s{i}'>Heading {i}</h2><p><a href='#s{(i % 12) + 1}'>go to heading {(i % 12) + 1}</a> "
    f"<a href='https://example.com/{i}'>external {i}</a></p><p>{LOREM * 3}</p>" for i in range(1, 13))
w("chrome_links.html", links, "<style>body{font:12pt serif} h2{break-before:page}</style>")

# 6. landscape A4 and mixed page sizes via named @page
w("chrome_landscape_a4.html", f"<h1>Landscape A4</h1><p>{LOREM * 10}</p>" * 3,
  "<style>@page{size:A4 landscape;margin:12mm} body{font:12pt sans-serif}</style>")
w("chrome_mixed_sizes.html",
  "<div class='a'><h1>Small</h1><p>" + LOREM + "</p></div>"
  "<div class='b'><h1>Large landscape</h1><p>" + LOREM * 3 + "</p></div>"
  "<div class='c'><h1>Tall</h1><p>" + LOREM + "</p></div>",
  "<style>@page a{size:4in 6in} @page b{size:11in 8.5in} @page c{size:5in 12in}"
  ".a{page:a;break-after:page}.b{page:b;break-after:page}.c{page:c} body{font:12pt serif;margin:0}</style>")

# 7. long document (60 pages) to stress page-tree sizes
long = "".join(f"<h2>Chapter {i}</h2><p>{LOREM * 5}</p>" for i in range(1, 61))
w("chrome_long_60p.html", long, "<style>body{font:12pt serif} h2{break-before:page}</style>")

# 8. symbols/math/emoji-ish + tagged
w("chrome_symbols.html",
  "<h1>Symbols</h1><p>∑ ∫ ∂ √ ∞ ≈ ≠ ≤ ≥ α β γ δ ← → ↔ © ® ™ € £ ¥ • ✓ ✗ ★</p>" * 10,
  "<style>body{font:16pt serif}</style>")
# 9. tiny single page
w("chrome_single_tiny.html", "<p>Hello PDF.</p>", "<style>body{font:12pt sans-serif}</style>")
print("wrote", len(os.listdir(out)), "html files to", out)
