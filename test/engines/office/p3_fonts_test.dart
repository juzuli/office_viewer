import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_families.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('family resolution', () {
    test('Office names map to the renamed bundled families', () {
      final r = FontRegistry();
      expect(r.familyFor('Arial'), 'OV Sans');
      expect(r.familyFor('Helvetica'), 'OV Sans');
      expect(r.familyFor('Times New Roman'), 'OV Serif');
      expect(r.familyFor('Courier New'), 'OV Mono');
      expect(r.familyFor('Calibri'), 'OV Humanist Metric');
      expect(r.familyFor('Cambria'), 'OV Caladea Metric');
      expect(r.familyFor(null), 'OV Sans');
      expect(r.familyFor(''), 'OV Sans');
    });

    test(
      'unknown names fall back by heuristics, and resolving is idempotent',
      () {
        final r = FontRegistry();
        expect(r.familyFor('Fira Code'), 'OV Mono');
        expect(r.familyFor('Garamond Premier Pro'), 'OV Serif');
        expect(r.familyFor('Segoe Sans Display'), 'OV Sans');
        expect(r.familyFor('Totally Unknown Face'), 'OV Sans');
        for (final f in BundledFonts.families) {
          expect(r.familyFor(f), f);
        }
      },
    );

    test('no bundled family carries an OFL Reserved Font Name', () {
      for (final f in BundledFonts.families) {
        final n = f.toLowerCase();
        for (final reserved in [
          'liberation',
          'arimo',
          'tinos',
          'cousine',
          'carlito',
        ]) {
          expect(n, isNot(contains(reserved)));
        }
      }
    });

    test('FontRegistry.custom adds host fonts and aliases', () {
      final r = FontRegistry.custom(
        families: {
          'Inter': [() async => ByteData(0)],
        },
        aliases: {'Segoe UI': 'Inter'},
      );
      expect(r.familyFor('Segoe UI'), 'Inter');
      expect(r.familyFor('inter'), 'Inter');
      expect(r.familyFor('Arial'), 'OV Sans');
    });
  });

  group('lazy, memoised loading', () {
    test('only the needed families load, each file once', () async {
      final loaded = <String>[];
      final r = FontRegistry(
        assetLoader: (asset) async {
          loaded.add(asset);
          return ByteData.sublistView(File(asset).readAsBytesSync());
        },
      );
      // Concurrent requests share one load per family.
      await Future.wait([
        r.ensureFamilies(['Arial']),
        r.ensureFamilies(['Helvetica', 'Arial']),
        r.ensureFamilies(['Calibri']),
      ]);
      expect(r.loadCount, 2, reason: 'sans and the Calibri metric family only');
      expect(loaded.length, 8, reason: '4 styles x 2 families');
      expect(loaded.where((a) => a.contains('OVSerif')), isEmpty);
      expect(r.registeredFamilies, {'OV Sans', 'OV Humanist Metric'});
      // Later calls are free.
      await r.ensureFamilies(['Arial']);
      expect(loaded.length, 8);
      await r.ensureFamilies(['Times New Roman']);
      expect(loaded.length, 12);
    });

    test('a missing style does not fail the family', () async {
      final r = FontRegistry(
        assetLoader: (asset) async {
          if (asset.contains('Italic')) throw const FileSystemException('gone');
          return ByteData.sublistView(File(asset).readAsBytesSync());
        },
      );
      await r.ensureFamilies(['Arial']);
      expect(r.registeredFamilies, contains('OV Sans'));
    });

    test(
      'the renamed families resolve and shape text from the bundle',
      () async {
        final r = FontRegistry();
        await r.ensureRegistered();
        expect(r.registeredFamilies, BundledFonts.families.toSet());
        // Metric compatibility: Arial widths come from OV Sans, Times from OV
        // Serif; the two differ, and neither is the engine's fallback width.
        double width(String family) {
          final b = ui.ParagraphBuilder(
            ui.ParagraphStyle(fontFamily: family, fontSize: 20),
          )..addText('The quick brown fox jumps over the lazy dog');
          final p = b.build()
            ..layout(const ui.ParagraphConstraints(width: 10000));
          return p.longestLine;
        }

        final sans = width('OV Sans');
        final serif = width('OV Serif');
        final mono = width('OV Mono');
        expect(sans, isNot(closeTo(serif, 1)));
        expect(mono, isNot(closeTo(sans, 1)));
        // Courier New metrics: 0.6 em per glyph (43 chars at 20pt = 516pt).
        expect(mono, closeTo(43 * 0.6 * 20, 1));
      },
    );

    test('bundled assets exist and fit the size budget', () {
      var total = 0;
      for (final f in BundledFonts.families) {
        for (final path in BundledFonts.assetsOf(f)) {
          final file = File(path);
          expect(file.existsSync(), isTrue, reason: path);
          total += file.lengthSync();
        }
      }
      // 20 files; the compressed total is recorded in assets/fonts/PROVENANCE.md.
      expect(total, lessThan(2 * 1024 * 1024));
      expect(File('assets/fonts/OFL.txt').existsSync(), isTrue);
      expect(File('assets/fonts/PROVENANCE.md').existsSync(), isTrue);
      expect(Uint8List(0), isEmpty);
    });
  });
}
