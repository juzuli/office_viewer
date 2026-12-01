// Ground truth from macOS PDFKit for every PDF in the corpus.
//   swift make_expected.swift <corpus_dir> <out.json>
import Foundation
import PDFKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let outURL = URL(fileURLWithPath: CommandLine.arguments[2])
// Known passwords for the encrypted fixtures (see PROVENANCE.md).
let passwords: [String: String] = [
    "quartz_encrypted_rc4_40.pdf": "user40",
    "quartz_encrypted_rc4_128.pdf": "user128",
    "pdfkit_encrypted_user.pdf": "open-sesame",
    "pdfkit_encrypted_cjk.pdf": "pass-cjk",
]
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
    entry["owner_only"] = doc.isEncrypted && !doc.isLocked && passwords[name] == nil
    var boxes: [[Double]] = []
    var rots: [Int] = []
    for i in 0..<doc.pageCount {
        let p = doc.page(at: i)!
        let b = p.bounds(for: .mediaBox)
        let vals: [Double] = [Double(b.minX), Double(b.minY), Double(b.maxX), Double(b.maxY)]
        boxes.append(vals.map { Double(Int(($0 * 1000.0).rounded())) / 1000.0 })
        rots.append(((p.rotation % 360) + 360) % 360)
    }
    entry["pages"] = doc.pageCount
    entry["mediaBoxes"] = boxes
    entry["rotations"] = rots
    result[name] = entry
}
let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
try data.write(to: outURL)
print("wrote \(result.count) entries")
