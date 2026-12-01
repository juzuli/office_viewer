import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/defaults.dart';
import 'package:office_viewer/src/engines/office/office_engine.dart';
import 'package:office_viewer/src/engines/pdf/pdf_engine.dart';
import 'package:office_viewer/testing.dart';

class _Engine extends FakeOfficeEngine {
  _Engine(
    String id,
    Set<OfficeFormat> formats, {
    this.available = true,
    super.openError,
  }) : super(engineId: id, formats: formats);
  final bool available;
  int warmUps = 0;
  @override
  bool get isAvailable => available;
  @override
  Future<void> warmUp() async => warmUps++;
}

/// Opens as `docx` but reports a mismatch with [actual].
class _MismatchEngine extends FakeOfficeEngine {
  _MismatchEngine(this.actual)
    : super(engineId: 'mismatch', formats: {OfficeFormat.docx});
  final OfficeFormat actual;
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async => throw FormatMismatchError('really $actual', actual: actual);
}

Uint8List _bytes(List<int> b) =>
    Uint8List.fromList([...b, ...List.filled(64, 0x20)]);
final _pdfBytes = _bytes('%PDF-1.7\n'.codeUnits);
const _docx = DocumentSource.file('a.docx');

void main() {
  group('defaults', () {
    test('built-ins are [PdfEngine, OfficeSuiteEngine] in that order', () {
      final engines = builtInEngines();
      expect(engines[0], isA<PdfEngine>());
      expect(engines[1], isA<OfficeSuiteEngine>());
      expect(engines, hasLength(2));
    });

    test('instance starts with the built-ins, lazily and once', () {
      final reg = OfficeEngineRegistry.instance;
      expect(identical(reg, OfficeEngineRegistry.instance), isTrue);
      expect(reg.engines.map((e) => e.id).take(2), ['pdf', 'office']);
      expect(
        reg.supportedFormats,
        containsAll([
          OfficeFormat.pdf,
          OfficeFormat.docx,
          OfficeFormat.xlsx,
          OfficeFormat.pptx,
        ]),
      );
    });

    test('the plain constructor is empty, withDefaults has the built-ins', () {
      expect(OfficeEngineRegistry().engines, isEmpty);
      expect(OfficeEngineRegistry.withDefaults().engines.map((e) => e.id), [
        'pdf',
        'office',
      ]);
      final custom = FakeOfficeEngine();
      expect(OfficeEngineRegistry(engines: [custom]).engines, [custom]);
    });

    test('each default registry owns fresh engine instances', () {
      final a = OfficeEngineRegistry.withDefaults();
      final b = OfficeEngineRegistry.withDefaults();
      expect(identical(a.engines.first, b.engines.first), isFalse);
    });
  });

  group('precedence, clear, reset, unregister', () {
    test('register puts custom engines before the built-ins, in order', () {
      final reg = OfficeEngineRegistry.withDefaults();
      final a = _Engine('a', {OfficeFormat.docx});
      final b = _Engine('b', {OfficeFormat.docx});
      reg
        ..register(a)
        ..register(b);
      expect(reg.engines.map((e) => e.id), ['a', 'b', 'pdf', 'office']);
      expect(
        reg.pick(OfficeFormat.docx),
        same(a),
        reason: 'a custom engine beats the built-in',
      );
      expect(reg.pick(OfficeFormat.pdf).id, 'pdf');
    });

    test('clear empties everything, built-ins included', () {
      final reg = OfficeEngineRegistry.withDefaults()
        ..register(FakeOfficeEngine());
      reg.clear();
      expect(reg.engines, isEmpty);
      expect(
        () => reg.pick(OfficeFormat.pdf),
        throwsA(isA<EngineUnavailableError>()),
      );
      expect(reg.supportedFormats, isEmpty);
    });

    test('register after clear works with no built-ins', () {
      final reg = OfficeEngineRegistry.withDefaults()..clear();
      final e = FakeOfficeEngine();
      reg.register(e);
      expect(reg.engines, [e]);
    });

    test('resetToDefaults restores exactly the built-ins', () {
      final reg = OfficeEngineRegistry.withDefaults();
      reg
        ..register(FakeOfficeEngine())
        ..clear()
        ..register(FakeOfficeEngine());
      reg.resetToDefaults();
      expect(reg.engines.map((e) => e.id), ['pdf', 'office']);
      reg.resetToDefaults(); // idempotent
      expect(reg.engines, hasLength(2));
    });

    test('unregister removes custom and built-in engines', () {
      final reg = OfficeEngineRegistry.withDefaults();
      final custom = FakeOfficeEngine();
      reg.register(custom);
      expect(reg.unregister(custom), isTrue);
      expect(reg.unregister(custom), isFalse);
      expect(reg.unregister(reg.engines.first), isTrue);
      expect(reg.engines.map((e) => e.id), ['office']);
    });

    test('engines is an unmodifiable snapshot', () {
      final reg = OfficeEngineRegistry.withDefaults();
      expect(() => reg.engines.add(FakeOfficeEngine()), throwsUnsupportedError);
    });
  });

  group('supported formats, extensions and MIME types', () {
    late OfficeEngineRegistry reg;
    setUp(() {
      reg = OfficeEngineRegistry(
        engines: [
          _Engine('a', {OfficeFormat.pdf, OfficeFormat.csv}),
          _Engine('off', {OfficeFormat.docx}, available: false),
        ],
      );
    });

    test('only available engines count', () {
      expect(reg.supportedFormats, {OfficeFormat.pdf, OfficeFormat.csv});
      expect(reg.isSupportedFormat(OfficeFormat.pdf), isTrue);
      expect(reg.isSupportedFormat(OfficeFormat.docx), isFalse);
      expect(reg.isSupportedFormat(OfficeFormat.unknown), isFalse);
    });

    test('extensions and MIME types are sorted and expanded per format', () {
      expect(reg.supportedExtensions, ['csv', 'pdf', 'tsv']);
      expect(reg.supportedMimeTypes, [
        'application/pdf',
        'text/csv',
        'text/tab-separated-values',
      ]);
    });

    test('isSupportedExtension / MimeType / FileName', () {
      expect(reg.isSupportedExtension('PDF'), isTrue);
      expect(reg.isSupportedExtension('.tsv'), isTrue);
      expect(reg.isSupportedExtension('docx'), isFalse);
      expect(reg.isSupportedMimeType('application/pdf; x=y'), isTrue);
      expect(reg.isSupportedMimeType('image/png'), isFalse);
      expect(reg.isSupportedFileName('x.pdf'), isTrue);
      expect(reg.isSupportedFileName('x'), isFalse);
    });

    test('the default registry lists the OOXML extensions for pickers', () {
      final exts = OfficeEngineRegistry.withDefaults().supportedExtensions;
      expect(
        exts,
        containsAll(['pdf', 'docx', 'xlsx', 'pptx', 'xls', 'doc', 'ppt']),
      );
    });
  });

  group('pick', () {
    test('first supporting engine wins; unavailable ones are skipped', () {
      final reg = OfficeEngineRegistry(
        engines: [
          _Engine('off', {OfficeFormat.docx}, available: false),
          _Engine('on', {OfficeFormat.docx}),
        ],
      );
      expect(reg.pick(OfficeFormat.docx).id, 'on');
    });

    test('empty registry vs unsupported format', () {
      expect(
        () => OfficeEngineRegistry().pick(OfficeFormat.pdf),
        throwsA(isA<EngineUnavailableError>()),
      );
      expect(
        () => OfficeEngineRegistry.withDefaults().pick(OfficeFormat.unknown),
        throwsA(isA<UnsupportedFormatError>()),
      );
    });

    test('every named format has a built-in engine; only unknown is not '
        'supported', () {
      final reg = OfficeEngineRegistry.withDefaults();
      for (final f in OfficeFormat.values) {
        if (f == OfficeFormat.unknown) continue;
        expect(reg.pick(f), isNotNull, reason: f.name);
      }
      expect(
        () => reg.pick(OfficeFormat.unknown),
        throwsA(
          isA<UnsupportedFormatError>().having(
            (e) => e.message,
            'm',
            'Unrecognised document type.',
          ),
        ),
      );
    });
  });

  group('detect', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('registry_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('content wins over the name, for bytes and files', () async {
      final reg = OfficeEngineRegistry();
      final d = await reg.detect(
        DocumentSource.bytes(_pdfBytes, fileName: 'report.docx'),
      );
      expect(d.format, OfficeFormat.pdf);
      final f = File('${dir.path}/x.docx')..writeAsBytesSync(_pdfBytes);
      expect(
        (await reg.detect(DocumentSource.file(f.path))).format,
        OfficeFormat.pdf,
      );
    });

    test(
      'an unreadable file is judged by name; engines report the read error',
      () async {
        final d = await OfficeEngineRegistry().detect(
          DocumentSource.file('${dir.path}/missing.xlsx'),
        );
        expect(d.format, OfficeFormat.xlsx);
        expect(d.container, ContainerKind.unknown);
      },
    );

    test('an empty document is corrupt before any dispatch', () async {
      final reg = OfficeEngineRegistry(engines: [FakeOfficeEngine()]);
      await expectLater(
        reg.detect(DocumentSource.bytes(Uint8List(0), fileName: 'a.docx')),
        throwsA(
          isA<CorruptDocumentError>().having(
            (e) => e.message,
            'm',
            contains('empty'),
          ),
        ),
      );
      final f = File('${dir.path}/empty.pdf')..writeAsBytesSync([]);
      await expectLater(
        reg.open(DocumentSource.file(f.path)),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test('uses the MIME type when the name says nothing', () async {
      final d = await OfficeEngineRegistry().detect(
        DocumentSource.bytes(
          Uint8List.fromList(List.filled(8, 0x20)),
          mimeType: 'text/csv',
        ),
      );
      expect(d.format, OfficeFormat.csv);
    });
  });

  group('open', () {
    test('dispatches by detected format, not by name', () async {
      final pdf = _Engine('pdf-e', {OfficeFormat.pdf});
      final word = _Engine('word-e', {OfficeFormat.docx});
      final reg = OfficeEngineRegistry(engines: [word, pdf]);
      final h = await reg.open(
        DocumentSource.bytes(_pdfBytes, fileName: 'a.docx'),
      );
      expect(pdf.openCount, 1);
      expect(word.openCount, 0);
      expect(h.format, OfficeFormat.pdf);
    });

    test(
      'unknown content throws UnsupportedFormatError; empty registry says so',
      () async {
        final reg = OfficeEngineRegistry(engines: [FakeOfficeEngine()]);
        await expectLater(
          reg.open(
            DocumentSource.bytes(_bytes([1, 2, 3]), fileName: 'mystery.bin'),
          ),
          throwsA(isA<UnsupportedFormatError>()),
        );
        await expectLater(
          OfficeEngineRegistry().open(
            DocumentSource.bytes(_bytes([1, 2, 3]), fileName: 'mystery.bin'),
          ),
          throwsA(isA<EngineUnavailableError>()),
        );
      },
    );

    test('re-dispatches once on FormatMismatchError', () async {
      final target = _Engine('pdf-e', {OfficeFormat.pdf});
      final reg = OfficeEngineRegistry(
        engines: [_MismatchEngine(OfficeFormat.pdf), target],
      );
      final h = await reg.open(_docx);
      expect(target.openCount, 1);
      expect(h, isNotNull);
    });

    test(
      'a mismatch with no engine for the actual format is unsupported',
      () async {
        final reg = OfficeEngineRegistry(
          engines: [_MismatchEngine(OfficeFormat.doc)],
        );
        await expectLater(
          reg.open(_docx),
          throwsA(isA<UnsupportedFormatError>()),
        );
      },
    );

    test(
      'a mismatch to unknown or to the same format is rethrown, not looped',
      () async {
        await expectLater(
          OfficeEngineRegistry(engines: [_MismatchEngine(OfficeFormat.unknown)])
              .open(_docx),
          throwsA(isA<FormatMismatchError>()),
        );
        await expectLater(
          OfficeEngineRegistry(engines: [_MismatchEngine(OfficeFormat.docx)])
              .open(_docx),
          throwsA(isA<FormatMismatchError>()),
        );
      },
    );

    test('re-dispatch happens only once: a second mismatch surfaces', () async {
      final reg = OfficeEngineRegistry(
        engines: [_MismatchEngine(OfficeFormat.pdf), _MismatchEnginePdf()],
      );
      await expectLater(reg.open(_docx), throwsA(isA<FormatMismatchError>()));
    });

    test('OfficeErrors from engines pass through untouched', () async {
      final reg = OfficeEngineRegistry(
        engines: [
          _Engine('e', {
            OfficeFormat.docx,
          }, openError: const IncorrectPasswordError()),
        ],
      );
      await expectLater(
        reg.open(_docx),
        throwsA(isA<IncorrectPasswordError>()),
      );
    });

    test(
      'foreign exceptions become UnexpectedEngineError with cause and stack',
      () async {
        final reg = OfficeEngineRegistry(
          engines: [
            _Engine('boomer', {
              OfficeFormat.docx,
            }, openError: StateError('boom')),
          ],
        );
        await expectLater(
          reg.open(_docx),
          throwsA(
            isA<UnexpectedEngineError>()
                .having((e) => e.cause, 'cause', isA<StateError>())
                .having((e) => e.stackTrace, 'stack', isNotNull)
                .having(
                  (e) => e.message,
                  'message',
                  allOf(contains('boomer'), contains('boom')),
                ),
          ),
        );
      },
    );

    test(
      'a cancelled token stops before dispatch and a late result is closed',
      () async {
        final source = CancellationSource()..cancel();
        final engine = _Engine('e', {OfficeFormat.docx});
        final reg = OfficeEngineRegistry(engines: [engine]);
        await expectLater(
          reg.open(_docx, options: OpenOptions(cancel: source.token)),
          throwsA(isA<OperationCancelledException>()),
        );
        expect(engine.openCount, 0);

        // Cancelled while the engine was opening, and the engine ignored it.
        final late = CancellationSource();
        final slow = FakeOfficeEngine(
          openDelay: const Duration(milliseconds: 30),
        );
        final reg2 = OfficeEngineRegistry(engines: [slow]);
        final future = reg2.open(
          _docx,
          options: OpenOptions(cancel: late.token),
        );
        Timer(const Duration(milliseconds: 5), late.cancel);
        await expectLater(future, throwsA(isA<OperationCancelledException>()));
      },
    );

    test(
      'a handle opened just after cancellation is closed, not leaked',
      () async {
        final late = CancellationSource();
        final engine = _IgnoresCancelEngine(late);
        final reg = OfficeEngineRegistry(engines: [engine]);
        await expectLater(
          reg.open(_docx, options: OpenOptions(cancel: late.token)),
          throwsA(isA<OperationCancelledException>()),
        );
        await Future<void>.delayed(Duration.zero);
        expect(engine.handle!.closeCalls, 1);
      },
    );
  });

  group('warmUp', () {
    test('warms every available engine and swallows failures', () async {
      final a = _Engine('a', {OfficeFormat.pdf});
      final off = _Engine('off', {OfficeFormat.docx}, available: false);
      final bad = _ThrowingWarmUp();
      final reg = OfficeEngineRegistry(engines: [a, off, bad]);
      await reg.warmUp();
      expect(a.warmUps, 1);
      expect(off.warmUps, 0);
      await OfficeViewer.warmUp(registry: reg);
      expect(a.warmUps, 2);
    });
  });
}

class _MismatchEnginePdf extends FakeOfficeEngine {
  _MismatchEnginePdf() : super(engineId: 'm2', formats: {OfficeFormat.pdf});
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async =>
      throw const FormatMismatchError('nope', actual: OfficeFormat.docx);
}

class _IgnoresCancelEngine extends FakeOfficeEngine {
  _IgnoresCancelEngine(this.source)
    : super(engineId: 'ig', formats: {OfficeFormat.docx});
  final CancellationSource source;
  FakeDocumentHandle? handle;
  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource s, {
    OpenOptions options = const OpenOptions(),
  }) async {
    final h = await super.open(s) as FakeDocumentHandle;
    handle = h;
    source.cancel(); // fires while "opening", result still returned
    return h;
  }
}

class _ThrowingWarmUp extends FakeOfficeEngine {
  _ThrowingWarmUp() : super(engineId: 'w');
  @override
  Future<void> warmUp() async => throw StateError('no warm');
}
