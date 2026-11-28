// Generates corpus PDFs with macOS CoreGraphics + PDFKit (local, no network).
//   swift make_quartz.swift <out_dir> <chrome_pdf_dir>
import Foundation
import CoreGraphics
import CoreText
import PDFKit

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args[1], isDirectory: true)
let chromeDir = URL(fileURLWithPath: args[2], isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func drawPage(_ ctx: CGContext, box: CGRect, label: String, hue: CGFloat) {
    var mb = box
    let info: [CFString: Any] = [kCGPDFContextMediaBox: Data(bytes: &mb, count: MemoryLayout<CGRect>.size)]
    ctx.beginPDFPage(info as CFDictionary)
    ctx.setFillColor(CGColor(red: hue, green: 0.6, blue: 1 - hue, alpha: 1))
    ctx.fill(CGRect(x: box.minX + 20, y: box.minY + 20, width: box.width - 40, height: box.height / 3))
    ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
    ctx.setLineWidth(3)
    ctx.stroke(CGRect(x: box.minX + 10, y: box.minY + 10, width: box.width - 20, height: box.height - 20))
    let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
    let attr = NSAttributedString(string: label, attributes: [.font: font])
    let line = CTLineCreateWithAttributedString(attr)
    ctx.textPosition = CGPoint(x: box.minX + 30, y: box.maxY - 60)
    CTLineDraw(line, ctx)
    ctx.endPDFPage()
}

func makeCG(_ name: String, boxes: [CGRect], aux: [CFString: Any] = [:]) {
    let url = out.appendingPathComponent(name)
    var first = boxes[0]
    guard let ctx = CGContext(url as CFURL, mediaBox: &first, aux as CFDictionary) else {
        print("FAILED CGContext \(name)"); return
    }
    for (i, b) in boxes.enumerated() {
        drawPage(ctx, box: b, label: "\(name) page \(i + 1)", hue: CGFloat(i % 5) / 5)
    }
    ctx.closePDF()
    print("wrote \(name)")
}

let letter = CGRect(x: 0, y: 0, width: 612, height: 792)
let a4 = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
makeCG("quartz_mixed_boxes.pdf", boxes: [
    letter, a4, CGRect(x: 0, y: 0, width: 300, height: 300),
    CGRect(x: 50, y: 50, width: 400, height: 600),            // non-zero origin
    CGRect(x: 0, y: 0, width: 1000, height: 200),
])
makeCG("quartz_single_a4.pdf", boxes: [a4])
makeCG("quartz_encrypted_rc4_40.pdf", boxes: [letter, a4], aux: [
    kCGPDFContextUserPassword: "user40", kCGPDFContextOwnerPassword: "owner40",
    kCGPDFContextEncryptionKeyLength: 40,
])
makeCG("quartz_encrypted_rc4_128.pdf", boxes: [letter, a4, letter], aux: [
    kCGPDFContextUserPassword: "user128", kCGPDFContextOwnerPassword: "owner128",
    kCGPDFContextEncryptionKeyLength: 128,
])

// --- PDFKit rewrites -------------------------------------------------------
func load(_ url: URL) -> PDFDocument { PDFDocument(url: url)! }

// Rotated pages.
do {
    let doc = load(out.appendingPathComponent("quartz_mixed_boxes.pdf"))
    for (i, rot) in [0, 90, 180, 270, 90].enumerated() { doc.page(at: i)!.rotation = rot }
    doc.write(to: out.appendingPathComponent("pdfkit_rotated.pdf"))
    print("wrote pdfkit_rotated.pdf")
}
// CropBox smaller than MediaBox.
do {
    let doc = load(chromeDir.appendingPathComponent("chrome_multipage.pdf"))
    for i in 0..<min(3, doc.pageCount) {
        doc.page(at: i)!.setBounds(CGRect(x: 40, y: 40, width: 400, height: 600), for: .cropBox)
    }
    // keep only 6 pages
    while doc.pageCount > 6 { doc.removePage(at: doc.pageCount - 1) }
    doc.write(to: out.appendingPathComponent("pdfkit_cropbox.pdf"))
    print("wrote pdfkit_cropbox.pdf")
}
// Encrypted by PDFKit: user password; owner-only; user+owner on a Chrome file.
do {
    let doc = load(chromeDir.appendingPathComponent("chrome_images.pdf"))
    let ok1 = doc.write(to: out.appendingPathComponent("pdfkit_encrypted_user.pdf"), withOptions: [
        .userPasswordOption: "open-sesame", .ownerPasswordOption: "owner-secret",
    ])
    let ok2 = doc.write(to: out.appendingPathComponent("pdfkit_encrypted_owner_only.pdf"), withOptions: [
        .ownerPasswordOption: "owner-only-secret",
    ])
    let doc3 = load(chromeDir.appendingPathComponent("chrome_cjk.pdf"))
    let ok3 = doc3.write(to: out.appendingPathComponent("pdfkit_encrypted_cjk.pdf"), withOptions: [
        .userPasswordOption: "pass-cjk", .ownerPasswordOption: "owner-cjk",
    ])
    print("wrote pdfkit encrypted: \(ok1) \(ok2) \(ok3)")
}
// Round-tripped by PDFKit (re-serialised object graph from a Chrome file).
do {
    let doc = load(chromeDir.appendingPathComponent("chrome_links_tagged_outline.pdf"))
    doc.write(to: out.appendingPathComponent("pdfkit_roundtrip_links.pdf"))
    print("wrote pdfkit_roundtrip_links.pdf")
}
