// Dev-only oracle: dumps reference structure and text of every PDF in a
// directory using macOS PDFKit (CoreGraphics' PDF parser) as ground truth for
// the pure-Dart PDF layer tests. Never shipped.
//
//   swift dump_pdfkit.swift <corpus_dir> <out.json> [charPages]
//
// Passwords come from <corpus_dir>/passwords.json ({"file.pdf": "pw"}) and
// <corpus_dir>/enc_passwords.json.
// Coordinates: PDFKit page space (origin bottom-left, unrotated page box
// space as PDFKit reports it); the Dart tests convert to part points.
import Foundation
import PDFKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outURL = URL(fileURLWithPath: CommandLine.arguments[2])
let charPages = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3]) ?? 2 : 2

var passwords: [String: String] = [:]
if let d = try? Data(contentsOf: dir.appendingPathComponent("passwords.json")),
    let j = try? JSONSerialization.jsonObject(with: d) as? [String: String]
{
    passwords = j
}

// enc_passwords.json (written by gen_encrypted.py): {"file": {"user": "..", "owner": ".."}}
if let d = try? Data(contentsOf: dir.appendingPathComponent("enc_passwords.json")),
    let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: String]]
{
    for (k, v) in j { if let u = v["user"], !u.isEmpty { passwords[k] = u } }
}

func r2(_ v: CGFloat) -> Double { (Double(v) * 100).rounded() / 100 }
func rect(_ r: CGRect) -> [Double] { [r2(r.minX), r2(r.minY), r2(r.maxX), r2(r.maxY)] }

/// Character boxes are stored as flat integers in tenths of a point
/// (left, bottom, right, top per UTF-16 unit) to keep the JSON small.
func tenths(_ r: CGRect) -> [Int] {
    [Int((r.minX * 10).rounded()), Int((r.minY * 10).rounded()), Int((r.maxX * 10).rounded()), Int((r.maxY * 10).rounded())]
}

func dest(_ d: PDFDestination?, _ doc: PDFDocument) -> [String: Any]? {
    guard let d = d, let p = d.page else { return nil }
    let idx = doc.index(for: p)
    var o: [String: Any] = ["page": idx]
    let pt = d.point
    if pt.x.isFinite && pt.y.isFinite && pt.x < 100000 && pt.y < 100000 && pt.x > -100000 && pt.y > -100000 {
        o["point"] = [r2(pt.x), r2(pt.y)]
    }
    return o
}

func outline(_ item: PDFOutline, _ doc: PDFDocument) -> [[String: Any]] {
    var out: [[String: Any]] = []
    for i in 0..<item.numberOfChildren {
        guard let c = item.child(at: i) else { continue }
        var o: [String: Any] = ["title": c.label ?? ""]
        if let d = dest(c.destination, doc) { o["dest"] = d }
        if let a = c.action as? PDFActionURL, let u = a.url { o["url"] = u.absoluteString }
        if let a = c.action as? PDFActionGoTo, let d = dest(a.destination, doc) { o["dest"] = d }
        let kids = outline(c, doc)
        if !kids.isEmpty { o["children"] = kids }
        out.append(o)
    }
    return out
}

var result: [String: Any] = [:]
let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".pdf") }.sorted()
for name in files {
    guard let doc = PDFDocument(url: dir.appendingPathComponent(name)) else {
        result[name] = ["error": "PDFKit could not open"]
        continue
    }
    var entry: [String: Any] = ["encrypted": doc.isEncrypted]
    if doc.isLocked {
        if let pw = passwords[name], doc.unlock(withPassword: pw) {
            entry["password"] = pw
        } else {
            entry["error"] = "locked"
            result[name] = entry
            continue
        }
    }
    entry["allowsCopying"] = doc.allowsCopying
    var pages: [[String: Any]] = []
    for i in 0..<doc.pageCount {
        guard let p = doc.page(at: i) else { continue }
        var pg: [String: Any] = [:]
        pg["mediaBox"] = rect(p.bounds(for: .mediaBox))
        pg["cropBox"] = rect(p.bounds(for: .cropBox))
        pg["rotation"] = ((p.rotation % 360) + 360) % 360
        pg["label"] = p.label ?? ""
        let s = p.string ?? ""
        pg["text"] = s
        if i < charPages && !s.isEmpty {
            var boxes: [Int] = []
            let ns = s as NSString
            for k in 0..<ns.length {
                boxes.append(contentsOf: tenths(p.characterBounds(at: k)))
            }
            pg["chars"] = boxes
        }
        var links: [[String: Any]] = []
        for a in p.annotations where a.type == "Link" {
            var l: [String: Any] = ["rect": rect(a.bounds)]
            if let u = a.url { l["url"] = u.absoluteString }
            if let d = dest(a.destination, doc) { l["dest"] = d }
            if let act = a.action as? PDFActionGoTo, let d = dest(act.destination, doc) { l["dest"] = d }
            if let act = a.action as? PDFActionURL, let u = act.url { l["url"] = u.absoluteString }
            links.append(l)
        }
        pg["links"] = links
        pages.append(pg)
    }
    entry["pages"] = pages
    if let root = doc.outlineRoot { entry["outline"] = outline(root, doc) }
    result[name] = entry
}
let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
try data.write(to: outURL)
print("wrote \(result.count) entries, \(data.count) bytes")
