// Fuzzing the DOC reader (deterministic seeds): any damage to a document may
// only produce a document or a typed OfficeError, never another exception and
// never a hang.
@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/doc/doc_to_ir.dart';
import 'package:office_viewer/src/engines/office/limits.dart';
import 'package:office_viewer/src/errors.dart';

import '../../helpers/cfb_writer.dart';
import 'synthetic_doc_fixtures.dart';

/// Applies a few random byte-level mutations to a copy of [src].
Uint8List _mutate(Uint8List src, Random r, {int? focusEnd}) {
  final b = Uint8List.fromList(src);
  if (b.isEmpty) return b;
  final kind = r.nextInt(6);
  final span = focusEnd == null || focusEnd > b.length ? b.length : focusEnd;
  switch (kind) {
    case 0: // flip a few bytes
      for (var i = 0; i < 1 + r.nextInt(8); i++) {
        b[r.nextInt(span)] ^= 1 << r.nextInt(8);
      }
    case 1: // overwrite with random bytes
      for (var i = 0; i < 1 + r.nextInt(6); i++) {
        b[r.nextInt(span)] = r.nextInt(256);
      }
    case 2: // zero a run
      final a = r.nextInt(span);
      final n = 1 + r.nextInt(64);
      for (var i = a; i < a + n && i < b.length; i++) {
        b[i] = 0;
      }
    case 3: // 0xFF a run (huge sizes / counts)
      final a = r.nextInt(span);
      final n = 1 + r.nextInt(8);
      for (var i = a; i < a + n && i < b.length; i++) {
        b[i] = 0xFF;
      }
    case 4: // truncate
      return Uint8List.sublistView(b, 0, r.nextInt(b.length));
    case 5: // swap two blocks
      final n = 1 + r.nextInt(32);
      final a = r.nextInt(max(1, b.length - n));
      final c = r.nextInt(max(1, b.length - n));
      for (var i = 0; i < n; i++) {
        final t = b[a + i];
        b[a + i] = b[c + i];
        b[c + i] = t;
      }
  }
  return b;
}

/// Reads [bytes] and checks the outcome is a document or a typed error.
/// Returns true for a document.
bool _readsOrTypedError(Uint8List bytes, ResourceLimits limits) {
  try {
    DocReader(limits: limits).readFile(bytes);
    return true;
  } on OfficeError {
    return false;
  }
}

void main() {
  // Tight limits keep a mutation that inflates a count from allocating much.
  const limits = ResourceLimits(
    maxUncompressedBytes: 8 << 20,
    maxTableCells: 5000,
  );

  group('mutated container (sample.doc)', () {
    test('byte-level damage to the compound file', () {
      final base = File('test/fixtures/legacy/sample.doc').readAsBytesSync();
      var docs = 0, typed = 0;
      for (var seed = 0; seed < 400; seed++) {
        final bytes = _mutate(base, Random(seed));
        _readsOrTypedError(bytes, limits) ? docs++ : typed++;
      }
      expect(docs + typed, 400);
      expect(typed, greaterThan(0));
    });
  });

  group('mutated Word streams', () {
    Map<String, Uint8List> streamsOf(Uint8List file) {
      final cfb = CfbReader.parse(file);
      return {
        for (final n in ['WordDocument', '0Table', '1Table', 'Data'])
          if (cfb.readStream(n) != null) n: cfb.readStream(n)!,
      };
    }

    final fixtures = <String, Uint8List>{
      'sample.doc': File('test/fixtures/legacy/sample.doc').readAsBytesSync(),
      'rich_textutil.doc': File(
        'test/fixtures/legacy/synthetic/rich_textutil.doc',
      ).readAsBytesSync(),
      ...syntheticDocFixtures(),
    };

    for (final e in fixtures.entries) {
      test('${e.key}: damage to each stream', () {
        final streams = streamsOf(e.value);
        var docs = 0, typed = 0;
        for (var seed = 0; seed < 300; seed++) {
          final r = Random(seed * 7919 + e.key.length);
          final target = streams.keys.elementAt(r.nextInt(streams.length));
          final copy = Map<String, Uint8List>.of(streams);
          // The FIB (first 1 KB of WordDocument) and the first part of the
          // table stream hold the structures every count/offset comes from.
          final focus =
              r.nextBool() &&
                  (target == 'WordDocument' || target.endsWith('Table'))
              ? 1024
              : null;
          copy[target] = _mutate(streams[target]!, r, focusEnd: focus);
          final file = buildCfbFile(copy);
          _readsOrTypedError(file, limits) ? docs++ : typed++;
        }
        expect(docs + typed, 300);
      });
    }

    test('every truncation of the WordDocument stream is handled', () {
      final streams = streamsOf(syntheticDocFixtures()['doc_features.doc']!);
      final word = streams['WordDocument']!;
      for (var n = 0; n < word.length; n += 61) {
        final copy = Map<String, Uint8List>.of(streams)
          ..['WordDocument'] = Uint8List.sublistView(word, 0, n);
        _readsOrTypedError(buildCfbFile(copy), limits);
      }
    });

    test('every truncation of the table stream is handled', () {
      final streams = streamsOf(syntheticDocFixtures()['doc_features.doc']!);
      final table = streams['1Table']!;
      for (var n = 0; n < table.length; n += 37) {
        final copy = Map<String, Uint8List>.of(streams)
          ..['1Table'] = Uint8List.sublistView(table, 0, n);
        _readsOrTypedError(buildCfbFile(copy), limits);
      }
    });

    test('lying FIB counts are bounded', () {
      final streams = streamsOf(syntheticDocFixtures()['doc_fastsaved.doc']!);
      Uint8List withCcp(int v) {
        final word = Uint8List.fromList(streams['WordDocument']!);
        // ccpText: 4th FibRgLw97 entry (32 + 2 + 28 + 2 + 3 * 4).
        word.buffer.asByteData().setUint32(
          32 + 2 + 28 + 2 + 12,
          v,
          Endian.little,
        );
        return buildCfbFile({...streams, 'WordDocument': word});
      }

      // A negative length is damage; a huge one is clamped to the text.
      expect(
        () => DocReader(limits: limits).readFile(withCcp(0xFFFFFFFF)),
        throwsA(isA<CorruptDocumentError>()),
      );
      final r = DocReader(limits: limits).readFile(withCcp(0x7FFFFFFF));
      expect(r.warnings.any((w) => w.contains('shorter')), isTrue);
      expect(r.document.body, isNotEmpty);
    });
  });
}
