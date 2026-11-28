import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/engine_support.dart';
import 'package:office_viewer/office_viewer.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('source_reader_'));
  tearDown(() => dir.deleteSync(recursive: true));

  File write(String name, List<int> bytes) =>
      File('${dir.path}/$name')..writeAsBytesSync(bytes);

  group('readSourceBytes', () {
    test('reads bytes sources as they are', () async {
      final b = Uint8List.fromList([1, 2, 3]);
      expect(await readSourceBytes(DocumentSource.bytes(b)), same(b));
    });

    test('reads a file', () async {
      final f = write('a.bin', [9, 8, 7]);
      expect(await readSourceBytes(DocumentSource.file(f.path)), [9, 8, 7]);
    });

    test('empty input is a corrupt-document error', () async {
      final f = write('empty', []);
      await expectLater(
        readSourceBytes(DocumentSource.file(f.path)),
        throwsA(
          isA<CorruptDocumentError>().having(
            (e) => e.message,
            'm',
            contains('empty'),
          ),
        ),
      );
      await expectLater(
        readSourceBytes(DocumentSource.bytes(Uint8List(0))),
        throwsA(isA<CorruptDocumentError>()),
      );
    });

    test(
      'a missing file is a corrupt-document error that keeps the cause',
      () async {
        await expectLater(
          readSourceBytes(DocumentSource.file('${dir.path}/nope.docx')),
          throwsA(
            isA<CorruptDocumentError>()
                .having((e) => e.message, 'm', contains('File not found'))
                .having((e) => e.cause, 'cause', isA<FileSystemException>()),
          ),
        );
      },
    );

    test('maxBytes is checked from the length, before reading', () async {
      final f = write('big', List.filled(100, 1));
      await expectLater(
        readSourceBytes(
          DocumentSource.file(f.path),
          options: const OpenOptions(maxBytes: 10),
        ),
        throwsA(
          isA<ResourceLimitError>()
              .having((e) => e.limit, 'limit', 'maxBytes')
              .having((e) => e.actual, 'actual', 100)
              .having((e) => e.max, 'max', 10),
        ),
      );
      await expectLater(
        readSourceBytes(
          DocumentSource.bytes(Uint8List(11)),
          options: const OpenOptions(maxBytes: 10),
        ),
        throwsA(isA<ResourceLimitError>()),
      );
    });

    test('a denied permission is an engine-unavailable error', () async {
      final f = write('locked', [1, 2, 3]);
      Process.runSync('chmod', ['000', f.path]);
      addTearDown(() => Process.runSync('chmod', ['644', f.path]));
      var readable = true;
      try {
        f.readAsBytesSync();
      } on FileSystemException {
        readable = false;
      }
      if (readable) return; // running as root: nothing to deny
      await expectLater(
        readSourceBytes(DocumentSource.file(f.path)),
        throwsA(
          isA<EngineUnavailableError>()
              .having((e) => e.message, 'm', contains('Permission denied'))
              .having((e) => e.cause, 'cause', isNotNull),
        ),
      );
    }, skip: Platform.isWindows);

    test('content:// style URIs explain themselves', () async {
      await expectLater(
        readSourceBytes(
          const DocumentSource.file('content://media/external/file/1'),
        ),
        throwsA(
          isA<EngineUnavailableError>().having(
            (e) => e.message,
            'm',
            contains('DocumentSource.bytes'),
          ),
        ),
      );
    });
  });

  group('readSourceHead', () {
    test('reads only the first bytes of a file', () async {
      final f = write('long', List.generate(10000, (i) => i % 251));
      final head = await readSourceHead(
        DocumentSource.file(f.path),
        length: 16,
      );
      expect(head.length, 16);
      expect(head.first, 0);
      expect(head[15], 15);
    });

    test('shorter sources return everything', () async {
      expect(
        await readSourceHead(DocumentSource.bytes(Uint8List.fromList([1, 2]))),
        [1, 2],
      );
      final f = write('short', [5]);
      expect(await readSourceHead(DocumentSource.file(f.path)), [5]);
      expect(
        await readSourceHead(DocumentSource.file(write('z', []).path)),
        isEmpty,
      );
    });

    test('bytes sources are sliced without copying everything', () async {
      final b = Uint8List(100);
      final head = await readSourceHead(DocumentSource.bytes(b), length: 10);
      expect(head.length, 10);
    });

    test('a missing file is reported like readSourceBytes does', () async {
      await expectLater(
        readSourceHead(DocumentSource.file('${dir.path}/missing')),
        throwsA(isA<CorruptDocumentError>()),
      );
    });
  });

  group('runOffUiIsolate', () {
    test('runs the task on another isolate and returns its result', () async {
      final here = Isolate.current.debugName;
      final there = await runOffUiIsolate(() => Isolate.current.debugName);
      expect(there, isNot(here));
      expect(await runOffUiIsolate(() async => 42), 42);
    });

    test('errors from the task propagate', () async {
      await expectLater(
        runOffUiIsolate<int>(() => throw const FormatException('x')),
        throwsA(isA<FormatException>()),
      );
    });

    test('a token cancelled before the start never runs the task', () async {
      final source = CancellationSource()..cancel();
      await expectLater(
        runOffUiIsolate(() => 1, cancel: source.token),
        throwsA(isA<OperationCancelledException>()),
      );
    });

    test('a token cancelled while the task runs discards the result', () async {
      final source = CancellationSource();
      final future = runOffUiIsolate(() {
        final end = DateTime.now().add(const Duration(milliseconds: 60));
        while (DateTime.now().isBefore(end)) {}
        return 1;
      }, cancel: source.token);
      source.cancel();
      await expectLater(future, throwsA(isA<OperationCancelledException>()));
    });
  });
}
