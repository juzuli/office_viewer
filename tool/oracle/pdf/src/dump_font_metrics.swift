// Dev-only: dumps advance widths and glyph names of the macOS system fonts
// that are metric-compatible with the PDF standard 14 fonts. Input to
// gen_font_tables.py, which writes the compact Dart tables (std14_metrics,
// glyph_list). Usage: swift dump_font_metrics.swift out.json
import CoreText
import Foundation

let fonts = [
    "Helvetica", "Helvetica-Bold", "Times-Roman", "Times-Bold", "Times-Italic",
    "Times-BoldItalic", "Courier", "Symbol", "ZapfDingbatsITC",
]
var result: [String: [[Any]]] = [:]
for name in fonts {
    let font = CTFontCreateWithName(name as CFString, 1000, nil)
    let cg = CTFontCopyGraphicsFont(font, nil)
    var rows: [[Any]] = []
    for cp in 0x20...0xFFFF {
        if cp >= 0xD800 && cp <= 0xDFFF { continue }
        var ch = UniChar(cp)
        var glyph = CGGlyph(0)
        if !CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1) || glyph == 0 { continue }
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &adv, 1)
        let gname = (cg.name(for: glyph) as String?) ?? ""
        rows.append([cp, Int(adv.width.rounded()), gname])
    }
    result[name] = rows
    FileHandle.standardError.write("\(name): \(rows.count) glyphs\n".data(using: .utf8)!)
}
let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
