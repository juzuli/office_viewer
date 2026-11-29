// The legacy sample deck (test/fixtures/legacy/sample.ppt, Apache POI
// pictures.ppt): slide 3 holds a WMF, slide 4 a PICT and slide 5 an EMF.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/office_handle.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

import '../helpers/tile_pixels.dart';

/// Pixels of [image] that carry ink (opaque and not white).
Future<int> _ink(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final b = data!.buffer.asUint8List();
  var n = 0;
  for (var i = 0; i + 3 < b.length; i += 4) {
    if (b[i + 3] > 128 && (b[i] < 240 || b[i + 1] < 240 || b[i + 2] < 240)) {
      n++;
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  test(
    'the WMF and EMF pictures render; the PICT stays a placeholder',
    () async {
      final handle = await OfficeSuiteEngine().open(
        DocumentSource.bytes(
          File('test/fixtures/legacy/sample.ppt').readAsBytesSync(),
          fileName: 'sample.ppt',
        ),
      ) as OfficeSuiteHandle;
      addTearDown(handle.close);

      for (final p in ['ppt/media/image3.wmf', 'ppt/media/image5.emf']) {
        final lease = await handle.images.resolve(ImageRef(p), 256);
        expect(lease.image, isNotNull, reason: p);
        expect(lease.image!.width, 256);
        expect(await _ink(lease.image!), greaterThan(256 * 40), reason: p);
        lease.release();
      }
      final pict = await handle.images.resolve(
        const ImageRef('ppt/media/image4.pict'),
        256,
      );
      expect(pict.image, isNull);
      pict.release();

      // On the slides: the picture frame (50..250 pt) shows the drawing on
      // slides 3 and 5 and the grey placeholder on slide 4.
      Future<int> placeholderPixels(int slide) async {
        final tile = await handle.renderTile(
          TileRequest(
            partIndex: slide,
            region: Offset.zero & handle.parts[slide].size,
            scale: 1,
          ),
        );
        var n = 0;
        for (var y = 60; y < 240; y += 6) {
          for (var x = 60; x < 240; x += 6) {
            if (await pixelAt(tile, x, y) == (224, 224, 224)) n++;
          }
        }
        tile.dispose();
        return n;
      }

      expect(await placeholderPixels(2), 0);
      expect(await placeholderPixels(4), 0);
      expect(await placeholderPixels(3), greaterThan(800));
    },
  );
}
