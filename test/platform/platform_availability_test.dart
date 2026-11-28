// Which engines run where: Linux opens the Office formats but has no PDF
// renderer, the web has pdf.js, and a FileSource cannot be read on the web.

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
// The web reader has no web-only imports, so the VM can run it directly: the
// conditional import in source_reader.dart picks it on dart.library.js_interop.
import 'package:office_viewer/src/io/source_reader_web.dart' as web_reader;

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  group('PdfEngine.platformHasBackend', () {
    test('every platform but Linux (and Fuchsia) has a renderer', () {
      for (final p in TargetPlatform.values) {
        final expected = switch (p) {
          TargetPlatform.android ||
          TargetPlatform.iOS ||
          TargetPlatform.macOS ||
          TargetPlatform.windows => true,
          TargetPlatform.linux || TargetPlatform.fuchsia => false,
        };
        expect(
          PdfEngine.platformHasBackend(platform: p),
          expected,
          reason: p.name,
        );
      }
    });

    test('the web always has one (pdf.js), whatever the platform', () {
      for (final p in TargetPlatform.values) {
        expect(PdfEngine.platformHasBackend(platform: p, web: true), isTrue);
      }
    });
  });

  group('Linux', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);

    test('the PDF engine is unavailable and says why', () {
      final engine = PdfEngine();
      expect(engine.isAvailable, isFalse);
      expect(engine.supports(OfficeFormat.pdf), isFalse);
      expect(
        engine.unavailableReason,
        'PDF rendering is not available on Linux',
      );
    });

    test(
      'a PDF is an EngineUnavailableError, Office formats still resolve',
      () {
        final registry = OfficeEngineRegistry.withDefaults();
        expect(
          () => registry.pick(OfficeFormat.pdf),
          throwsA(
            isA<EngineUnavailableError>().having(
              (e) => e.message,
              'message',
              'PDF rendering is not available on Linux',
            ),
          ),
        );
        for (final f in [
          OfficeFormat.docx,
          OfficeFormat.xlsx,
          OfficeFormat.pptx,
          OfficeFormat.doc,
          OfficeFormat.xls,
          OfficeFormat.ppt,
        ]) {
          expect(registry.pick(f).id, 'office', reason: f.name);
        }
        expect(registry.isSupportedFormat(OfficeFormat.pdf), isFalse);
        expect(registry.supportedExtensions, isNot(contains('pdf')));
        expect(registry.supportedExtensions, contains('docx'));
      },
    );

    test('opening PDF bytes through the registry reports the same error', () {
      final registry = OfficeEngineRegistry.withDefaults();
      final pdf = Uint8List.fromList('%PDF-1.4\n%%EOF\n'.codeUnits);
      expect(
        registry.open(DocumentSource.bytes(pdf, fileName: 'a.pdf')),
        throwsA(isA<EngineUnavailableError>()),
      );
    });
  });

  group('web source reader', () {
    const file = DocumentSource.file('/tmp/a.docx');

    test('a FileSource is refused with a clear error', () {
      const message =
          'File paths are unavailable on web; use DocumentSource.bytes';
      expect(
        web_reader.readSourceBytes(file),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'message',
            message,
          ),
        ),
      );
      expect(
        web_reader.readSourceHead(file),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('bytes are size-checked and empty bytes are corrupt', () async {
      final ok = Uint8List.fromList([1, 2, 3]);
      expect(await web_reader.readSourceBytes(DocumentSource.bytes(ok)), ok);
      expect(
        web_reader.readSourceBytes(
          DocumentSource.bytes(ok),
          options: const OpenOptions(maxBytes: 2),
        ),
        throwsA(isA<ResourceLimitError>()),
      );
      expect(
        web_reader.readSourceBytes(DocumentSource.bytes(Uint8List(0))),
        throwsA(isA<CorruptDocumentError>()),
      );
      expect(
        await web_reader.readSourceHead(DocumentSource.bytes(ok), length: 2),
        [1, 2],
      );
    });
  });
}
