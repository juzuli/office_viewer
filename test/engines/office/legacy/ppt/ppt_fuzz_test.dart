@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/container/cfb_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_records.dart';
import 'package:office_viewer/src/engines/office/legacy/odraw/odraw_shapes.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_reader.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_text.dart';
import 'package:office_viewer/src/engines/office/legacy/ppt/ppt_to_ir.dart';
import 'package:office_viewer/src/engines/office/limits.dart';

import 'ppt_writer.dart';

/// A deck that touches every record family the reader handles.
Uint8List _richDeck() {
  final png = BlipSpec.png([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
  final style = styleTextProp(
    [
      (8, 0, pf(align: 1, bullet: true, bulletChar: 0x2022, leftMargin: 240)),
      (5, 1, pf(bullet: false)),
    ],
    [
      (6, cf(bold: true, size: 24, color: colorIdx(scheme: 3))),
      (7, cf(italic: true, fontRef: 1)),
    ],
  );
  return buildPpt(
    PptDoc(
      hyperlinks: const [HyperlinkSpec(1, target: 'https://example.com')],
      blips: [png, BlipSpec.emf(List.filled(60, 2))],
      master: MasterSpec(
        styles: [
          txMasterStyle(0, [(pf(align: 1), cf(size: 40))]),
          txMasterStyle(1, [
            (
              pf(bullet: true, bulletChar: 0x2022, leftMargin: 240),
              cf(size: 28),
            ),
            (pf(leftMargin: 480), cf(size: 24)),
          ]),
        ],
        shapes: [
          ShapeSpec(type: 1, anchor: (0, 0, 800, 800), placeholderId: 1),
        ],
      ),
      slides: [
        SlideSpec(
          outline: const [TextSpec('Outline', textType: 0)],
          shapes: [
            ShapeSpec(
              type: 1,
              anchor: (80, 80, 800, 400),
              placeholderId: 0x0D,
              outlineIndex: 0,
            ),
            ShapeSpec.textBox(
              (800, 800, 4000, 1600),
              TextSpec(
                'Hello World\rsecond',
                style: style,
                links: const [(0, 5, 1)],
              ),
            ),
            ShapeSpec(
              anchor: (800, 800, 1600, 1600),
              groupSpace: (0, 0, 400, 400),
              children: [
                ShapeSpec(type: 3, childAnchor: (0, 0, 200, 200)),
                ShapeSpec.picture((0, 200, 200, 400), 1),
              ],
            ),
            ShapeSpec.picture((100, 100, 300, 300), 2),
          ],
        ),
        SlideSpec(
          hidden: true,
          shapes: [ShapeSpec(type: 20, anchor: (0, 0, 80, 8))],
        ),
      ],
    ),
    edits: 2,
  );
}

/// Reads [bytes]; only typed errors (or a presentation) are acceptable. The
/// IR conversion runs too.
void _readOrTyped(Uint8List bytes, {ResourceLimits? limits}) {
  try {
    final ppt = PptReader(limits: limits ?? ResourceLimits.defaults)
        .readFile(bytes);
    pptToIr(ppt, includeHidden: true);
  } on OfficeError {
    // typed: fine.
  }
}

void _mutate(Uint8List bytes, Random rng) {
  final n = 1 + rng.nextInt(8);
  for (var k = 0; k < n; k++) {
    final at = rng.nextInt(bytes.length);
    switch (rng.nextInt(4)) {
      case 0:
        bytes[at] = rng.nextInt(256);
      case 1:
        bytes[at] = 0xFF; // sizes and counts to the maximum
      case 2:
        bytes[at] = 0;
      default:
        bytes[at] ^= 1 << rng.nextInt(8);
    }
  }
}

void main() {
  group('fuzz (deterministic seeds)', () {
    test('mutated PowerPoint Document streams of a synthetic deck', () {
      final file = _richDeck();
      final cfb = CfbReader.parse(file);
      final doc = cfb.readStream('PowerPoint Document')!;
      final cu = cfb.readStream('Current User')!;
      final pics = cfb.readStream('Pictures');
      var read = 0, typed = 0;
      for (var seed = 0; seed < 1500; seed++) {
        final rng = Random(seed);
        final bytes = Uint8List.fromList(doc);
        _mutate(bytes, rng);
        final stream = rng.nextInt(10) == 0
            ? Uint8List.sublistView(bytes, 0, rng.nextInt(bytes.length))
            : bytes;
        try {
          final ppt = PptReader().readStreams(
            document: stream,
            currentUser: cu,
            pictures: pics,
          );
          pptToIr(ppt, includeHidden: true);
          read++;
        } on OfficeError {
          typed++;
        }
      }
      expect(read + typed, 1500);
      expect(read, greaterThan(100), reason: 'many mutations are harmless');
      expect(typed, greaterThan(50), reason: 'and many are caught');
    });

    test('mutated sample.ppt streams', () {
      final file = File('test/fixtures/legacy/sample.ppt').readAsBytesSync();
      final cfb = CfbReader.parse(file);
      final doc = cfb.readStream('PowerPoint Document')!;
      final cu = cfb.readStream('Current User')!;
      final pics = cfb.readStream('Pictures')!;
      for (var seed = 0; seed < 800; seed++) {
        final rng = Random(10000 + seed);
        final bytes = Uint8List.fromList(doc);
        _mutate(bytes, rng);
        final p = rng.nextInt(6) == 0
            ? Uint8List.sublistView(pics, 0, rng.nextInt(pics.length))
            : pics;
        try {
          final ppt = PptReader().readStreams(
            document: bytes,
            currentUser: cu,
            pictures: p,
          );
          pptToIr(ppt, includeHidden: true);
        } on OfficeError {
          // typed
        }
      }
    });

    test('mutated whole files (container damage included)', () {
      final base = _richDeck();
      for (var seed = 0; seed < 500; seed++) {
        final rng = Random(20000 + seed);
        final bytes = Uint8List.fromList(base);
        _mutate(bytes, rng);
        final cut = rng.nextInt(10) == 0
            ? Uint8List.sublistView(bytes, 0, rng.nextInt(bytes.length))
            : bytes;
        _readOrTyped(cut);
      }
    });

    test('mutated Current User streams', () {
      final cfb = CfbReader.parse(_richDeck());
      final doc = cfb.readStream('PowerPoint Document')!;
      final cu = cfb.readStream('Current User')!;
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(30000 + seed);
        final bytes = Uint8List.fromList(cu);
        _mutate(bytes, rng);
        try {
          PptReader().readStreams(document: doc, currentUser: bytes);
        } on OfficeError {
          // typed
        }
      }
    });

    test('mutated OfficeArt drawings only produce typed errors', () {
      final drawing = ppDrawing([
        ShapeSpec(
          type: 3,
          anchor: (0, 0, 80, 80),
          props: [
            Prop(0x0181, rgb(1, 2, 3)),
            Prop(0x00C0, 0, complex: utf16('x\u0000')),
          ],
        ),
        ShapeSpec(
          anchor: (0, 0, 80, 80),
          groupSpace: (0, 0, 8, 8),
          children: [ShapeSpec(type: 1, childAnchor: (0, 0, 4, 4))],
        ),
      ]);
      for (var seed = 0; seed < 1000; seed++) {
        final rng = Random(40000 + seed);
        final bytes = Uint8List.fromList(drawing);
        _mutate(bytes, rng);
        final recs = OdRecords.read(bytes, 0, bytes.length);
        for (final r in recs) {
          final dg = r.child(OdType.dgContainer);
          if (dg == null) continue;
          try {
            OdDrawingParser(limits: const OdLimits(maxShapes: 100)).parse(dg);
          } on OfficeError {
            // typed
          }
        }
      }
    });

    test('mutated text style records never throw untyped errors', () {
      final style = styleTextProp(
        [(8, 0, pf(align: 1, bullet: true, bulletChar: 0x2022))],
        [(8, cf(bold: true, size: 24, color: colorIdx(scheme: 3)))],
      );
      final atom = rec(0, 0, 0x0FA1, style);
      for (var seed = 0; seed < 1000; seed++) {
        final rng = Random(50000 + seed);
        final bytes = Uint8List.fromList(atom);
        _mutate(bytes, rng);
        final r = OdRecords.at(bytes, 0, bytes.length)!;
        final runs = parseStyleTextProp(r, rng.nextInt(20));
        runs.characterAt(rng.nextInt(20));
        runs.paragraphAt(rng.nextInt(20));
        parseTxMasterStyle(r);
        parseTextRuler(r);
      }
    });

    test('truncating the deck at every length is typed or readable', () {
      final cfb = CfbReader.parse(_richDeck());
      final doc = cfb.readStream('PowerPoint Document')!;
      final cu = cfb.readStream('Current User')!;
      for (var len = 0; len < doc.length; len += 7) {
        try {
          PptReader().readStreams(
            document: Uint8List.sublistView(doc, 0, len),
            currentUser: cu,
          );
        } on OfficeError {
          // typed
        }
      }
    });
  });
}
