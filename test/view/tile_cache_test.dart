import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/controller/render_caches.dart';
import 'package:office_viewer/src/view/tiles/tile_cache.dart';
import 'package:office_viewer/src/view/tiles/tile_key.dart';

TileKey _key(int i, {int part = 0}) =>
    TileKey(docId: 0, part: part, revision: 0, level: 0, col: i, row: 0);

/// A 16x16 image: 1024 bytes.
Future<ui.Image> _image(ImageLedger ledger) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
      .drawRect(const ui.Rect.fromLTWH(0, 0, 16, 16), ui.Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(16, 16);
  picture.dispose();
  return ledger.adopt(image);
}

void main() {
  const tile = 16 * 16 * 4;

  testWidgets('evicts least recently used tiles over the byte budget and '
      'disposes them', (tester) async {
    await tester.runAsync(() async {
      final ledger = ImageLedger();
      final cache = TileCache(maxBytes: tile * 3, ledger: ledger);
      final images = <ui.Image>[];
      for (var i = 0; i < 3; i++) {
        final img = await _image(ledger);
        images.add(img);
        expect(cache.put(_key(i), img), isTrue);
      }
      expect(cache.usedBytes, tile * 3);
      cache.get(_key(0)); // 0 is now the most recently used
      final extra = await _image(ledger);
      cache.put(_key(3), extra);
      expect(cache.contains(_key(1)), isFalse, reason: 'LRU entry evicted');
      expect(images[1].debugDisposed, isTrue);
      expect(cache.contains(_key(0)), isTrue);
      expect(cache.usedBytes, tile * 3);
      expect(ledger.live, 3);
      cache.clear();
      expect(ledger.live, 0);
      expect(images.every((i) => i.debugDisposed), isTrue);
    });
  });

  testWidgets('pinned tiles are never evicted (the budget may be exceeded)', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final ledger = ImageLedger();
      final cache = TileCache(maxBytes: tile * 2, ledger: ledger);
      final pinned = {_key(0), _key(1), _key(2)};
      cache.setPinned(pinned);
      for (var i = 0; i < 3; i++) {
        cache.put(_key(i), await _image(ledger));
      }
      expect(cache.length, 3, reason: 'all visible tiles stay');
      expect(cache.usedBytes, tile * 3);
      // An unpinned newcomer is the one to go, even though it is newest.
      final newcomer = await _image(ledger);
      cache.put(_key(9), newcomer);
      expect(cache.contains(_key(9)), isFalse);
      expect(newcomer.debugDisposed, isTrue);
      // Once the tiles scroll out of view they can be trimmed.
      cache.setPinned(const {});
      cache.trimTo(tile);
      expect(cache.length, 1);
      cache.clear();
      expect(ledger.live, 0);
    });
  });

  testWidgets('replacing a key disposes the old image; an oversized image is '
      'refused and stays with the caller', (tester) async {
    await tester.runAsync(() async {
      final ledger = ImageLedger();
      final cache = TileCache(maxBytes: tile, ledger: ledger);
      final a = await _image(ledger);
      final b = await _image(ledger);
      cache.put(_key(0), a);
      cache.put(_key(0), b);
      expect(a.debugDisposed, isTrue);
      expect(b.debugDisposed, isFalse);
      expect(cache.length, 1);

      final tiny = TileCache(maxBytes: tile - 1, ledger: ledger);
      final c = await _image(ledger);
      expect(tiny.put(_key(0), c), isFalse);
      expect(c.debugDisposed, isFalse, reason: 'ownership stayed with caller');
      ledger.release(c);
      cache.clear();
      expect(ledger.live, 0);
    });
  });

  testWidgets('evictPart and evictWhere drop what changed; close refuses '
      'late images', (tester) async {
    await tester.runAsync(() async {
      final ledger = ImageLedger();
      final cache = TileCache(maxBytes: tile * 10, ledger: ledger);
      for (var i = 0; i < 3; i++) {
        cache.put(_key(i, part: 0), await _image(ledger));
        cache.put(_key(i, part: 1), await _image(ledger));
      }
      cache.evictPart(0);
      expect(cache.keys.every((k) => k.part == 1), isTrue);
      expect(ledger.live, 3);
      cache.evictWhere((k) => k.col == 2);
      expect(cache.length, 2);
      cache.close();
      expect(ledger.live, 0);
      final late = await _image(ledger);
      expect(cache.put(_key(7), late), isFalse);
      ledger.release(late);
      expect(ledger.live, 0);
    });
  });

  testWidgets('RenderCaches: new document, parts evicted, trims, dispose', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final caches = RenderCaches(tileBytes: tile * 8 * 8);
      final ledger = caches.ledger;
      for (var i = 0; i < 6; i++) {
        caches.tiles.put(_key(i, part: i % 2), await _image(ledger));
      }
      caches.thumbnails.put(
        const TileKey.base(docId: 0, part: 0, revision: 0),
        await _image(ledger),
      );
      expect(ledger.live, 7);
      caches.evictParts([1]);
      expect(caches.tiles.keys.every((k) => k.part == 0), isTrue);
      expect(ledger.live, 4);

      final docId = caches.docId;
      caches.resetForNewDocument();
      expect(caches.docId, docId + 1);
      expect(ledger.live, 0);

      for (var i = 0; i < 4; i++) {
        caches.tiles.put(_key(i), await _image(ledger));
      }
      caches.trim(); // half the budget (32 tiles) keeps all four
      expect(caches.tiles.length, 4);
      caches.setBudget(tile * 2);
      expect(caches.tiles.length, 2);
      caches.trim(aggressive: true);
      expect(caches.tiles.length, 0);

      caches.tiles.put(_key(0), await _image(ledger));
      caches.dispose();
      expect(ledger.live, 0);
      expect(ledger.created, ledger.disposed);
    });
  });
}
