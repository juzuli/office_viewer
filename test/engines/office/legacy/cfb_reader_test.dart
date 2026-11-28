import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/limits.dart';

import '../helpers/cfb_writer.dart';

Uint8List _pattern(int n, [int seed = 1]) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) (i * 31 + seed) & 0xFF]);

void _setU32(Uint8List b, int offset, int v) =>
    ByteData.sublistView(b).setUint32(offset, v, Endian.little);

int _getU32(Uint8List b, int offset) =>
    ByteData.sublistView(b).getUint32(offset, Endian.little);

/// Overwrites the FAT entry of [sid] (FAT sector 0 of a small container).
void _setFat(Uint8List b, int sid, int next) {
  final ss = b[30] == 12 ? 4096 : 512;
  final fatSector = _getU32(b, 76);
  _setU32(b, (fatSector + 1) * ss + sid * 4, next);
}

Matcher get _corrupt => throwsA(isA<CorruptDocumentError>());

void main() {
  group('CfbReader: round trips', () {
    for (final version in [3, 4]) {
      final label = version == 3 ? '512-byte' : '4096-byte';
      test('$label sectors: mini and regular streams', () {
        final streams = {
          'Tiny': _pattern(10),
          'Mini': _pattern(1000, 2),
          'JustUnder': _pattern(4095, 3),
          'JustOver': _pattern(4096, 4),
          'Big': _pattern(20000, 5),
          'Empty': Uint8List(0),
        };
        final cfb = CfbReader.parse(buildCfbFile(streams, version: version));
        expect(cfb.sectorSize, version == 3 ? 512 : 4096);
        expect(cfb.majorVersion, version);
        for (final e in streams.entries) {
          final entry = cfb.find(e.key)!;
          expect(entry.isStream, isTrue);
          expect(entry.size, e.value.length, reason: e.key);
          expect(cfb.read(entry), e.value, reason: e.key);
        }
      });
    }

    test('stream bytes are independent copies', () {
      final cfb = CfbReader.parse(buildCfbFile({'A': _pattern(100)}));
      final a = cfb.readStream('A')!;
      a[0] = 0xEE;
      expect(cfb.readStream('A')![0], isNot(0xEE));
    });

    test('nested storages and case-insensitive path find', () {
      final cfb = CfbReader.parse(
        buildCfbFile(
          {
            'ObjectPool/_1/Ole10Native': _pattern(300),
            'ObjectPool/_2/Contents': _pattern(5000),
            'WordDocument': _pattern(70),
          },
          storages: ['Empty Storage'],
        ),
      );
      expect(cfb.find('objectpool/_1/OLE10NATIVE')!.size, 300);
      expect(cfb.find('/ObjectPool/_2/Contents')!.size, 5000);
      expect(cfb.find('ObjectPool')!.isStorage, isTrue);
      expect(cfb.find('Empty Storage')!.isStorage, isTrue);
      expect(cfb.find('Nope'), isNull);
      expect(cfb.find('ObjectPool/Nope'), isNull);
      expect(cfb.find('Root Entry'), same(cfb.root));
      expect(cfb.find(''), same(cfb.root));
      expect(cfb.root.type, CfbEntryType.root);
      expect(cfb.children(cfb.find('ObjectPool')!).map((e) => e.name), [
        '_1',
        '_2',
      ]);
      expect(
        cfb.find('ObjectPool/_1/Ole10Native')!.path,
        'ObjectPool/_1/Ole10Native',
      );
      // readStream on a storage / missing entry is null.
      expect(cfb.readStream('ObjectPool'), isNull);
      expect(cfb.readStream('missing'), isNull);
    });

    test('sibling order is by length then alphabetical', () {
      final cfb = CfbReader.parse(
        buildCfbFile({
          'bb': _pattern(1),
          'a': _pattern(1),
          'ccc': _pattern(1),
          'AA': _pattern(1),
          'zzzz': _pattern(1),
        }),
      );
      expect(cfb.children(cfb.root).map((e) => e.name), [
        'a',
        'AA',
        'bb',
        'ccc',
        'zzzz',
      ]);
    });

    test('a directory spanning several sectors (v3 and v4)', () {
      for (final v in [3, 4]) {
        final streams = {
          for (var i = 0; i < 150; i++) 'Stream$i': _pattern(i + 1, i),
        };
        final cfb = CfbReader.parse(buildCfbFile(streams, version: v));
        expect(cfb.entries.length, 151);
        expect(cfb.readStream('Stream149'), streams['Stream149']);
        expect(cfb.readStream('stream0'), streams['Stream0']);
      }
    });

    test('DIFAT: more than 109 FAT sectors', () {
      final streams = {'Data': _pattern(30000), 'Small': _pattern(200)};
      final bytes = buildCfbFile(streams, extraFatSectors: 250);
      // The extra FAT sectors force a DIFAT chain (250 > 109 + 127).
      expect(_getU32(bytes, 72), greaterThanOrEqualTo(2));
      final cfb = CfbReader.parse(bytes);
      expect(cfb.readStream('Data'), streams['Data']);
      expect(cfb.readStream('Small'), streams['Small']);
    });

    test('a last sector that is cut short reads as zeros', () {
      final data = _pattern(1500);
      // Drop the trailing zero padding of the last sector, as some writers
      // do: the stream (stored in ordinary sectors) must still be readable.
      final full = buildCfbFile({'Big': data, 'Pad': _pattern(4096)});
      var end = full.length;
      while (end > 0 && full[end - 1] == 0) {
        end--;
      }
      final cfb = CfbReader.parse(Uint8List.sublistView(full, 0, end));
      expect(cfb.readStream('Big'), data);
    });

    test('maxBytes rejects a larger stream before reading it', () {
      final cfb = CfbReader.parse(buildCfbFile({'A': _pattern(5000)}));
      expect(
        () => cfb.read(cfb.find('A')!, maxBytes: 4999),
        throwsA(
          isA<ResourceLimitError>().having((e) => e.limit, 'limit', 'maxBytes'),
        ),
      );
      expect(cfb.read(cfb.find('A')!, maxBytes: 5000), hasLength(5000));
    });

    test('reading a storage is a programmer error', () {
      final cfb = CfbReader.parse(buildCfbFile({}, storages: ['S']));
      expect(() => cfb.read(cfb.find('S')!), throwsArgumentError);
    });
  });

  group('sniffCfb', () {
    Uint8List build(List<String> names, {List<String> storages = const []}) =>
        buildCfbFile({
          for (final n in names) n: _pattern(8),
        }, storages: storages);

    test('classifies by root stream names', () {
      expect(
        sniffCfb(
          build(
            ['EncryptionInfo', 'EncryptedPackage'],
            storages: ['\u0006DataSpaces'],
          ),
        ),
        CfbKind.encryptedOoxml,
      );
      expect(
        sniffCfb(build(['EncryptionInfo', 'EncryptedPackage'])),
        CfbKind.encryptedOoxml,
      );
      expect(sniffCfb(build(['WordDocument', '1Table'])), CfbKind.word97);
      expect(sniffCfb(build(['Workbook'])), CfbKind.excel97);
      expect(sniffCfb(build(['Book'])), CfbKind.excel97);
      expect(
        sniffCfb(build(['PowerPoint Document', 'Current User'])),
        CfbKind.powerPoint97,
      );
      expect(sniffCfb(build(['SomethingElse'])), CfbKind.unknown);
      expect(sniffCfb(build(['workbook'])), CfbKind.excel97);
    });

    test('IRM packages are rightsManaged', () {
      final irm = buildCfbFile({
        '\u0006DataSpaces/TransformInfo/DRMEncryptedTransform/\u0006Primary':
            _pattern(16),
        'EncryptedPackage': _pattern(64),
      });
      expect(sniffCfb(irm), CfbKind.rightsManaged);
      // DataSpaces without EncryptionInfo is rights managed too.
      expect(
        sniffCfb(
          buildCfbFile(
            {'EncryptedPackage': _pattern(8)},
            storages: ['\u0006DataSpaces'],
          ),
        ),
        CfbKind.rightsManaged,
      );
    });

    test('one of the two encryption streams alone is not encrypted OOXML', () {
      expect(sniffCfb(build(['EncryptionInfo'])), CfbKind.unknown);
      expect(sniffCfb(build(['EncryptedPackage'])), CfbKind.unknown);
    });

    test('garbage is unknown, never an exception', () {
      expect(sniffCfb(Uint8List(0)), CfbKind.unknown);
      expect(sniffCfb(Uint8List(4096)), CfbKind.unknown);
    });

    test('the real legacy samples', () {
      CfbKind kind(String f) =>
          sniffCfb(File('test/fixtures/legacy/$f').readAsBytesSync());
      expect(kind('sample.doc'), CfbKind.word97);
      expect(kind('sample.xls'), CfbKind.excel97);
      expect(kind('sample.ppt'), CfbKind.powerPoint97);
    });

    test('the real samples parse and expose their streams', () {
      final xls = CfbReader.parse(
        File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
      );
      expect(xls.find('Workbook')!.size, greaterThan(1000));
      expect(xls.find('\u0005SummaryInformation'), isNotNull);
      final doc = CfbReader.parse(
        File('test/fixtures/legacy/sample.doc').readAsBytesSync(),
      );
      expect(doc.find('WordDocument'), isNotNull);
      expect(doc.find('1Table') ?? doc.find('0Table'), isNotNull);
      final ppt = CfbReader.parse(
        File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
      );
      expect(ppt.find('PowerPoint Document'), isNotNull);
      expect(ppt.find('Current User'), isNotNull);
      expect(ppt.find('Pictures'), isNotNull);
    });
  });

  group('CfbReader: damaged files are typed errors', () {
    final good = buildCfbFile({
      'Small': _pattern(100),
      'Big': _pattern(6000),
      'Workbook': _pattern(5000),
    });

    test('signature, header, geometry', () {
      expect(() => CfbReader.parse(Uint8List(0)), _corrupt);
      expect(() => CfbReader.parse(Uint8List(2048)), _corrupt);
      expect(
        () => CfbReader.parse(Uint8List.sublistView(good, 0, 300)),
        _corrupt,
      );
      expect(
        () => CfbReader.parse(Uint8List.sublistView(good, 0, 512)),
        _corrupt,
      );
      for (final mutate in <void Function(Uint8List)>[
        (b) => b[30] = 10, // sector shift
        (b) => b[30] = 12, // v3 with 4096 shift
        (b) => b[26] = 5, // major version
        (b) => b[28] = 0, // byte order
        (b) => b[32] = 7, // mini sector shift
      ]) {
        final bad = Uint8List.fromList(good);
        mutate(bad);
        expect(() => CfbReader.parse(bad), _corrupt);
      }
      expect(CfbReader.tryParse(Uint8List(2048)), isNull);
      expect(CfbReader.tryParse(good), isNotNull);
    });

    test('out-of-range sectors', () {
      final badDir = Uint8List.fromList(good);
      _setU32(badDir, 48, 0x7FFFFFF);
      expect(() => CfbReader.parse(badDir), _corrupt);

      final badFat = Uint8List.fromList(good);
      _setU32(badFat, 76, 0x7FFFFFF); // first FAT sector id
      expect(() => CfbReader.parse(badFat), _corrupt);

      // Truncated before the directory sector.
      expect(
        () => CfbReader.parse(Uint8List.sublistView(good, 0, 1024)),
        _corrupt,
      );
    });

    test('a FAT with no sectors', () {
      final bad = Uint8List.fromList(good);
      for (var i = 0; i < 109; i++) {
        _setU32(bad, 76 + i * 4, 0xFFFFFFFF);
      }
      expect(() => CfbReader.parse(bad), _corrupt);
    });

    test('directory chain that loops', () {
      expect(
        () => CfbReader.parse(
          buildCfbFile({'A': _pattern(10)}, loopDirectory: true),
        ),
        _corrupt,
      );
      expect(
        () => CfbReader.parse(buildCfb([('A', 2)], loopDirectory: true)),
        _corrupt,
      );
    });

    test('DIFAT chain that loops', () {
      final bytes = buildCfbFile({'A': _pattern(10)}, extraFatSectors: 120);
      final difat = _getU32(bytes, 68);
      // The DIFAT sector's "next" pointer refers to itself.
      _setU32(bytes, (difat + 1) * 512 + 127 * 4, difat);
      _setU32(bytes, 72, 5); // claims more DIFAT sectors than exist
      expect(() => CfbReader.parse(bytes), _corrupt);
    });

    test('DIFAT sector out of range', () {
      final bytes = buildCfbFile({'A': _pattern(10)}, extraFatSectors: 120);
      _setU32(bytes, 68, 0x00FFFFF0);
      expect(() => CfbReader.parse(bytes), _corrupt);
    });

    test('directory tree that loops', () {
      // Root's child points at entry 1, whose left sibling is itself.
      final bytes = buildCfbFile({'A': _pattern(10), 'B': _pattern(10)});
      final cfb = CfbReader.parse(bytes);
      final dirSector = _getU32(bytes, 48);
      final entry = cfb.find('A')!.id;
      final base = (dirSector + 1) * 512 + entry * 128;
      _setU32(bytes, base + 68, entry); // left = self
      expect(() => CfbReader.parse(bytes), _corrupt);
    });

    test('directory link to a missing entry', () {
      final bytes = buildCfbFile({'A': _pattern(10)});
      final dirSector = _getU32(bytes, 48);
      _setU32(bytes, (dirSector + 1) * 512 + 76, 99); // root.child = 99
      expect(() => CfbReader.parse(bytes), _corrupt);
    });

    test('a directory without a root entry', () {
      final bytes = buildCfbFile({'A': _pattern(10)});
      final dirSector = _getU32(bytes, 48);
      bytes[(dirSector + 1) * 512 + 66] = 2; // root typed as a stream
      expect(() => CfbReader.parse(bytes), _corrupt);
    });

    test('a directory entry with a bad type or name length', () {
      final bytes = buildCfbFile({'A': _pattern(10)});
      final dirSector = _getU32(bytes, 48);
      final a = (dirSector + 1) * 512 + 128;
      final badType = Uint8List.fromList(bytes)..[a + 66] = 9;
      expect(() => CfbReader.parse(badType), _corrupt);
      final badName = Uint8List.fromList(bytes)..[a + 64] = 200;
      expect(() => CfbReader.parse(badName), _corrupt);
    });

    test('stream larger than the file', () {
      final bytes = buildCfbFile({'Big': _pattern(6000)});
      final cfb = CfbReader.parse(bytes);
      final dirSector = _getU32(bytes, 48);
      final base = (dirSector + 1) * 512 + cfb.find('Big')!.id * 128;
      _setU32(bytes, base + 120, bytes.length + 1);
      final reparsed = CfbReader.parse(bytes);
      expect(() => reparsed.read(reparsed.find('Big')!), _corrupt);
    });

    test('a 64-bit size in a v4 file is corrupt, in v3 its high half is '
        'ignored', () {
      for (final v in [3, 4]) {
        final bytes = buildCfbFile({'S': _pattern(600)}, version: v);
        final ss = v == 3 ? 512 : 4096;
        final cfb = CfbReader.parse(bytes);
        final dirSector = _getU32(bytes, 48);
        final base = (dirSector + 1) * ss + cfb.find('S')!.id * 128;
        _setU32(bytes, base + 124, 1); // size high = 1
        final again = CfbReader.parse(bytes);
        if (v == 4) {
          expect(() => again.read(again.find('S')!), _corrupt);
        } else {
          expect(again.read(again.find('S')!), hasLength(600));
        }
      }
    });

    test('a stream whose FAT chain loops or ends early', () {
      final bytes = buildCfbFile({'Big': _pattern(9000)});
      final big = CfbReader.parse(bytes).find('Big')!;
      final loop = Uint8List.fromList(bytes);
      _setFat(loop, big.startSector, big.startSector);
      final loopReader = CfbReader.parse(loop);
      expect(() => loopReader.read(loopReader.find('Big')!), _corrupt);

      final short = Uint8List.fromList(bytes);
      _setFat(short, big.startSector, 0xFFFFFFFE); // ends after 1 sector
      final shortReader = CfbReader.parse(short);
      expect(() => shortReader.read(shortReader.find('Big')!), _corrupt);

      final outOfRange = Uint8List.fromList(bytes);
      _setFat(outOfRange, big.startSector, 0x7FFFFFF);
      final oorReader = CfbReader.parse(outOfRange);
      expect(() => oorReader.read(oorReader.find('Big')!), _corrupt);
    });

    test('a stream starting in a free/marker sector', () {
      final bytes = buildCfbFile({'Big': _pattern(9000)});
      final cfb = CfbReader.parse(bytes);
      final dirSector = _getU32(bytes, 48);
      final base = (dirSector + 1) * 512 + cfb.find('Big')!.id * 128;
      _setU32(bytes, base + 116, 0xFFFFFFFD);
      final r = CfbReader.parse(bytes);
      expect(() => r.read(r.find('Big')!), _corrupt);
    });

    test('mini stream: bad mini sector chain', () {
      final bytes = buildCfbFile({'Mini': _pattern(300)});
      final cfb = CfbReader.parse(bytes);
      final dirSector = _getU32(bytes, 48);
      final base = (dirSector + 1) * 512 + cfb.find('Mini')!.id * 128;
      _setU32(bytes, base + 116, 5000); // start beyond the mini stream
      final r = CfbReader.parse(bytes);
      expect(() => r.read(r.find('Mini')!), _corrupt);
    });

    test('mini stream larger than the file', () {
      final bytes = buildCfbFile({'Mini': _pattern(300)});
      final dirSector = _getU32(bytes, 48);
      _setU32(bytes, (dirSector + 1) * 512 + 120, bytes.length + 10);
      final r = CfbReader.parse(bytes);
      expect(() => r.read(r.find('Mini')!), _corrupt);
    });

    test('a mini FAT chain that loops', () {
      final bytes = buildCfbFile({'Mini': _pattern(300)});
      final miniFat = _getU32(bytes, 60);
      // mini FAT sector entry 0 -> 0 (the stream starts at mini sector 0).
      _setU32(bytes, (miniFat + 1) * 512, 0);
      final r = CfbReader.parse(bytes);
      expect(() => r.read(r.find('Mini')!), _corrupt);
    });
  });

  group('CfbReader: limits', () {
    test('more than maxCfbEntries directory entries', () {
      final bytes = buildCfbFile({
        for (var i = 0; i < 40; i++) 'S$i': _pattern(4),
      });
      expect(
        () => CfbReader.parse(
          bytes,
          limits: const ResourceLimits(maxCfbEntries: 20),
        ),
        throwsA(
          isA<ResourceLimitError>()
              .having((e) => e.limit, 'limit', 'maxCfbEntries')
              .having((e) => e.max, 'max', 20),
        ),
      );
      // The default limit is 4096.
      expect(ResourceLimits.defaults.maxCfbEntries, 4096);
      expect(CfbReader.parse(bytes).entries, hasLength(41));
    });

    test('a hostile directory of 5000 entries is rejected by default', () {
      final bytes = buildCfbFile({
        for (var i = 0; i < 5000; i++) 's$i': Uint8List(0),
      });
      expect(() => CfbReader.parse(bytes), throwsA(isA<ResourceLimitError>()));
    });

    test('tryParse still throws the limit error', () {
      final bytes = buildCfbFile({
        for (var i = 0; i < 40; i++) 'S$i': _pattern(4),
      });
      expect(
        () => CfbReader.tryParse(
          bytes,
          limits: const ResourceLimits(maxCfbEntries: 20),
        ),
        throwsA(isA<ResourceLimitError>()),
      );
    });
  });

  group('CfbReader: fuzz (deterministic seeds)', () {
    // Any mutation of a valid container must parse, read and sniff without
    // throwing anything but CorruptDocumentError / ResourceLimitError.
    test('random byte mutations', () {
      final seeds = [
        buildCfbFile({
          'Workbook': _pattern(9000),
          'Small': _pattern(77),
          'Dir/Inner': _pattern(4200),
        }),
        buildCfbFile({'A': _pattern(30000), 'B': _pattern(10)}, version: 4),
        File('test/fixtures/legacy/sample.xls').readAsBytesSync(),
      ];
      var parsed = 0, rejected = 0;
      for (var s = 0; s < seeds.length; s++) {
        final base = seeds[s];
        final rng = Random(1234 + s);
        for (var i = 0; i < 400; i++) {
          final bytes = Uint8List.fromList(base);
          final n = 1 + rng.nextInt(8);
          for (var k = 0; k < n; k++) {
            // Bias towards the header and directory, where structure lives.
            final pos = rng.nextBool()
                ? rng.nextInt(min(bytes.length, 1024))
                : rng.nextInt(bytes.length);
            bytes[pos] = rng.nextInt(256);
          }
          final cut = rng.nextInt(10) == 0
              ? Uint8List.sublistView(bytes, 0, rng.nextInt(bytes.length))
              : bytes;
          try {
            final cfb = CfbReader.parse(cut);
            for (final e in cfb.entries) {
              if (e.isStream) {
                try {
                  cfb.read(e, maxBytes: 1 << 20);
                } on OfficeError {
                  // typed: fine
                }
              }
            }
            cfb.kind;
            parsed++;
          } on CorruptDocumentError {
            rejected++;
          } on ResourceLimitError {
            rejected++;
          }
        }
      }
      expect(parsed + rejected, 1200);
      expect(rejected, greaterThan(0));
      expect(parsed, greaterThan(0));
    });

    test('truncation at every 64th byte', () {
      final base = buildCfbFile({
        'Workbook': _pattern(9000),
        'Small': _pattern(77),
      });
      for (var cut = 0; cut < base.length; cut += 64) {
        try {
          final cfb = CfbReader.parse(Uint8List.sublistView(base, 0, cut));
          for (final e in cfb.entries.where((e) => e.isStream)) {
            try {
              cfb.read(e);
            } on OfficeError {
              // typed
            }
          }
        } on OfficeError {
          // typed
        }
      }
    });
  });
}
