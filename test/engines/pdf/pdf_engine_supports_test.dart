import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/pdfrx_adapter.dart';

void main() {
  test('PdfEngine only claims PDF', () {
    final e = PdfEngine();
    expect(e.id, 'pdf');
    expect(e.formats, {OfficeFormat.pdf});
    expect(e.supports(OfficeFormat.pdf), isTrue);
    expect(e.supports(OfficeFormat.docx), isFalse);
    expect(e.supports(OfficeFormat.xlsx), isFalse);
  });
}
