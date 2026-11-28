// Dev-only: re-writes a PDF with PDFKit's password options so the Dart
// security handler can be checked against an independent encryptor.
//   swift make_encrypted_pdfkit.swift <in.pdf> <out.pdf> <userPw> <ownerPw>
// The macOS PDFKit encryptor writes AES (see PROVENANCE.md for the revision
// observed on the generating machine).
import Foundation
import PDFKit

let a = CommandLine.arguments
guard a.count >= 5, let doc = PDFDocument(url: URL(fileURLWithPath: a[1])) else {
    print("usage: make_encrypted_pdfkit.swift in.pdf out.pdf userPw ownerPw")
    exit(1)
}
var opts: [PDFDocumentWriteOption: Any] = [.ownerPasswordOption: a[4]]
if !a[3].isEmpty { opts[.userPasswordOption] = a[3] }
if !doc.write(to: URL(fileURLWithPath: a[2]), withOptions: opts) {
    print("write failed")
    exit(2)
}
print("wrote \(a[2])")
