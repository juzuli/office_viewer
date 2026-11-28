import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';

import 'pdf/fake_pdf_backend.dart';

void main() {
  group('built-in engines extend the public base classes', () {
    test('PdfEngine', () {
      final e = PdfEngine();
      expect(e, isA<OfficeEngine>());
      expect(e.id, 'pdf');
      expect(e.formats, {OfficeFormat.pdf});
      expect(e.isAvailable, isTrue);
    });

    test(
      'OfficeSuiteEngine claims OOXML and legacy XLS and PPT (DOC comes later)',
      () {
        final e = OfficeSuiteEngine();
        expect(e, isA<OfficeEngine>());
        expect(e.id, 'office');
        expect(e.formats, {
          OfficeFormat.docx,
          OfficeFormat.xlsx,
          OfficeFormat.pptx,
          OfficeFormat.xls,
          OfficeFormat.ppt,
        });
        expect(e.supports(OfficeFormat.xls), isTrue);
        expect(e.supports(OfficeFormat.doc), isFalse);
        expect(e.supports(OfficeFormat.ppt), isTrue);
        expect(e.supports(OfficeFormat.pdf), isFalse);
      },
    );
  });

  group('OfficeSuiteEngine open errors', () {
    final engine = OfficeSuiteEngine();

    test(
      'a legacy Word file is a FormatMismatchError naming the real format',
      () async {
        for (final (name, format) in [('sample.doc', OfficeFormat.doc)]) {
          await expectLater(
            engine.open(DocumentSource.file('test/fixtures/legacy/$name')),
            throwsA(
              isA<FormatMismatchError>().having(
                (e) => e.actual,
                'actual',
                format,
              ),
            ),
            reason: name,
          );
        }
      },
    );

    test('a legacy Excel file opens, whatever its extension says', () async {
      for (final name in ['sample.xls', 'sample.bin', 'sample.xlsx']) {
        final handle = await engine.open(
          DocumentSource.bytes(
            File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
            fileName: name,
          ),
        );
        expect(handle.format, OfficeFormat.xls, reason: name);
        expect(handle.parts, hasLength(3), reason: name);
        await handle.close();
      }
    });

    test(
      'through the registry: XLS and PPT open, DOC is still unsupported',
      () async {
        final reg = OfficeEngineRegistry.withDefaults();
        final handle = await reg.open(
          const DocumentSource.file('test/fixtures/legacy/sample.xls'),
        );
        expect(handle.format, OfficeFormat.xls);
        await handle.close();
        final ppt = await reg.open(
          const DocumentSource.file('test/fixtures/legacy/sample.ppt'),
        );
        expect(ppt.format, OfficeFormat.ppt);
        await ppt.close();
        for (final ext in ['doc']) {
          await expectLater(
            reg.open(DocumentSource.file('test/fixtures/legacy/sample.$ext')),
            throwsA(
              isA<UnsupportedFormatError>().having(
                (e) => e.message,
                'm',
                contains('.$ext'),
              ),
            ),
          );
        }
      },
    );

    test('a missing file is corrupt, an empty one too', () async {
      await expectLater(
        engine.open(
          const DocumentSource.file('test/fixtures/office/nope.docx'),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
      await expectLater(
        engine.open(DocumentSource.bytes(Uint8List(0), fileName: 'a.docx')),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('maxBytes is a typed ResourceLimitError', () async {
      await expectLater(
        engine.open(
          const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
          options: const OpenOptions(maxBytes: 100),
        ),
        throwsA(
          isA<ResourceLimitError>().having((e) => e.limit, 'limit', 'maxBytes'),
        ),
      );
    });

    test('garbage is a corrupt-document error with its cause', () async {
      await expectLater(
        engine.open(
          DocumentSource.bytes(
            Uint8List.fromList(List.filled(64, 7)),
            fileName: 'a.docx',
          ),
        ),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('a cancelled token throws OperationCancelledException', () async {
      final source = CancellationSource()..cancel();
      await expectLater(
        engine.open(
          const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
          options: OpenOptions(cancel: source.token),
        ),
        throwsA(isA<OperationCancelledException>()),
      );
    });
  });

  group('end to end through the default registry', () {
    final reg = OfficeEngineRegistry.withDefaults();

    test('a pptx opens by content, renders an ImageTile and closes', () async {
      final h = await reg.open(
        const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
      );
      addTearDown(h.close);
      expect(h.format, OfficeFormat.pptx);
      expect(h.parts, hasLength(8));
      expect(h.capabilities, contains(OfficeCapability.cancellation));
      expect(h.partsFinal, isTrue);
      expect(h.isClosed, isFalse);
      final tile = await h.renderTile(
        const TileRequest(
          partIndex: 0,
          region: Rect.fromLTWH(0, 0, 100, 100),
          scale: 1,
        ),
      );
      expect(tile, isA<ImageTile>());
      expect(tile.byteSize, 100 * 100 * 4);
      tile.dispose();
      await h.close();
      expect(h.isClosed, isTrue);
      await h.close(); // idempotent
    });

    test('a pdf named .docx is opened by the PDF engine', () async {
      final bytes = await File('test/fixtures/pdf/quartz_single_a4.pdf')
          .readAsBytes();
      final pdfReg = OfficeEngineRegistry(
        engines: [
          PdfEngine(backend: FakePdfBackend()),
          OfficeSuiteEngine(),
        ],
      );
      final h = await pdfReg.open(
        DocumentSource.bytes(bytes, fileName: 'misnamed.docx'),
      );
      addTearDown(h.close);
      expect(h.format, OfficeFormat.pdf);
    });

    test('a cancelled render throws OperationCancelledException', () async {
      final h = await reg.open(
        const DocumentSource.file('test/fixtures/office/sample_deck.pptx'),
      );
      addTearDown(h.close);
      final source = CancellationSource()..cancel();
      await expectLater(
        h.renderTile(
          const TileRequest(
            partIndex: 0,
            region: Rect.fromLTWH(0, 0, 10, 10),
            scale: 1,
          ),
          cancel: source.token,
        ),
        throwsA(isA<OperationCancelledException>()),
      );
    });
  });
}
