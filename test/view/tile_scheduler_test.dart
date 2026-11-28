import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/view/tiles/thumbnail_cache.dart';
import 'package:office_viewer/src/view/tiles/tile_cache.dart';
import 'package:office_viewer/src/view/tiles/tile_key.dart';
import 'package:office_viewer/src/view/tiles/tile_scheduler.dart';

class _Call {
  _Call(this.request, this.token);
  final TileRequest request;
  final CancellationToken? token;
  final Completer<RenderedTile> result = Completer();
}

/// A handle whose renders the test completes by hand.
class _GateHandle extends OfficeDocumentHandle {
  _GateHandle({this.slots = 2, this.honorsCancel = false});
  final int slots;

  /// Whether a cancelled render returns at once (like a well behaved engine).
  final bool honorsCancel;
  final List<_Call> calls = [];
  int failuresLeft = 0;
  int attempts = 0;

  @override
  OfficeFormat get format => OfficeFormat.pdf;
  @override
  List<PartInfo> get parts => const [
    PartInfo(index: 0, kind: PartKind.page, size: Size(1000, 1000)),
  ];
  @override
  int get maxConcurrentRenders => slots;
  @override
  bool get isClosed => false;
  @override
  Future<void> close() async {}

  @override
  Future<RenderedTile> renderTile(
    TileRequest request, {
    CancellationToken? cancel,
  }) {
    attempts++;
    if (failuresLeft > 0) {
      failuresLeft--;
      return Future.error(StateError('boom'));
    }
    final call = _Call(request, cancel);
    calls.add(call);
    if (honorsCancel) {
      cancel?.addListener(() {
        if (!call.result.isCompleted) {
          call.result.completeError(const OperationCancelledException());
        }
      });
    }
    return call.result.future;
  }
}

TileKey _key(int i, {int part = 0, bool base = false}) => base
    ? TileKey.base(docId: 0, part: part, revision: 0)
    : TileKey(docId: 0, part: part, revision: 0, level: 0, col: i, row: 0);

WantedTile _want(
  int i, {
  int rank = 1,
  double distance = 0,
  bool base = false,
  int part = 0,
}) => WantedTile(
  key: _key(i, part: part, base: base),
  region: Rect.fromLTWH(i * 512.0, 0, 512, 512),
  scale: 1,
  rank: rank,
  distance: distance,
);

Future<RenderedTile> _tile({int size = 4}) async {
  final recorder = PictureRecorder();
  Canvas(recorder)
      .drawRect(Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()), Paint());
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  picture.dispose();
  return ImageTile(image);
}

class _Rig {
  _Rig({
    int slots = 2,
    Duration backoff = const Duration(milliseconds: 5),
    bool honorsCancel = false,
  }) : handle = _GateHandle(slots: slots, honorsCancel: honorsCancel) {
    ledger = ImageLedger();
    tiles = TileCache(maxBytes: 1 << 24, ledger: ledger);
    thumbs = ThumbnailCache(maxBytes: 1 << 24, ledger: ledger);
    scheduler = TileScheduler(
      handle: handle,
      tiles: tiles,
      thumbnails: thumbs,
      ledger: ledger,
      baseBackoff: backoff,
      onChanged: () => changes++,
    );
  }
  final _GateHandle handle;
  late final ImageLedger ledger;
  late final TileCache tiles;
  late final ThumbnailCache thumbs;
  late final TileScheduler scheduler;
  int changes = 0;

  List<int> get startedCols => [
    for (final c in handle.calls) c.request.region.left ~/ 512,
  ];

  Future<void> flush() =>
      Future<void>.delayed(const Duration(milliseconds: 15));
}

void main() {
  testWidgets('starts work ordered by rank, then distance', (tester) async {
    await tester.runAsync(() async {
      final rig = _Rig(slots: 1);
      rig.scheduler.update([
        _want(5, rank: 3, distance: 1),
        _want(4, rank: 1, distance: 9),
        _want(3, rank: 1, distance: 2),
        _want(2, rank: 0, base: true, distance: 50),
        _want(1, rank: 2, distance: 3),
      ]);
      final order = <int>[];
      for (var i = 0; i < 5; i++) {
        await rig.flush();
        final call = rig.handle.calls.last;
        order.add(
          call.request.priority == TilePriority.thumbnail
              ? -call.request.region.left.toInt() ~/ 512 - 100
              : call.request.region.left ~/ 512,
        );
        call.result.complete(await _tile());
      }
      await rig.flush();
      // base(2) first, then the visible tiles nearest first (3, 4), then the
      // nearby base (1), then the nearby tile (5).
      expect(order, [-102, 3, 4, -101, 5]);
      expect(rig.handle.calls.map((c) => c.request.priority).toList(), [
        TilePriority.thumbnail,
        TilePriority.visible,
        TilePriority.visible,
        TilePriority.thumbnail,
        TilePriority.nearby,
      ]);
      rig.scheduler.dispose();
      rig.tiles.close();
      rig.thumbs.close();
    });
  });

  testWidgets('never runs more renders than the handle allows', (tester) async {
    await tester.runAsync(() async {
      final rig = _Rig(slots: 2);
      rig.scheduler.update([
        for (var i = 0; i < 6; i++) _want(i, distance: i.toDouble()),
      ]);
      await rig.flush();
      expect(rig.handle.calls.length, 2);
      expect(rig.scheduler.inflightCount, 2);
      expect(rig.scheduler.queuedCount, 4);
      rig.handle.calls[0].result.complete(await _tile());
      await rig.flush();
      expect(rig.handle.calls.length, 3, reason: 'a slot freed, next started');
      for (final c in rig.handle.calls.skip(1).toList()) {
        if (!c.result.isCompleted) c.result.complete(await _tile());
      }
      for (var i = 0; i < 6; i++) {
        await rig.flush();
        for (final c in rig.handle.calls.toList()) {
          if (!c.result.isCompleted) c.result.complete(await _tile());
        }
      }
      await rig.flush();
      expect(rig.tiles.length, 6);
      expect(rig.startedCols, [0, 1, 2, 3, 4, 5]);
      rig.scheduler.dispose();
      rig.tiles.close();
    });
  });

  testWidgets('tiles that leave the wanted set are cancelled and a late '
      'result is disposed', (tester) async {
    await tester.runAsync(() async {
      final rig = _Rig(slots: 2);
      rig.scheduler.update([_want(0), _want(1)]);
      await rig.flush();
      expect(rig.handle.calls.length, 2);
      // Scroll away: only tile 7 is wanted now.
      rig.scheduler.update([_want(7)]);
      expect(rig.handle.calls[0].token!.isCancelled, isTrue);
      expect(rig.handle.calls[1].token!.isCancelled, isTrue);
      // Cancelled renders still occupy their slots until they return.
      await rig.flush();
      expect(rig.handle.calls.length, 2);
      // They return late: results are dropped and disposed.
      final late = await _tile();
      final lateImage = (late as ImageTile).image;
      rig.handle.calls[0].result.complete(late);
      rig.handle.calls[1].result.complete(await _tile());
      await rig.flush();
      expect(lateImage.debugDisposed, isTrue);
      expect(rig.tiles.length, 0);
      expect(rig.ledger.live, 0);
      // Now the freed slots serve the new tile.
      expect(rig.handle.calls.length, 3);
      expect(rig.handle.calls.last.request.region.left, 7 * 512);
      expect(rig.handle.calls.last.token!.isCancelled, isFalse);
      rig.handle.calls.last.result.complete(await _tile());
      await rig.flush();
      expect(rig.tiles.contains(_key(7)), isTrue);
      expect(rig.ledger.live, 1);
      rig.scheduler.dispose();
      rig.tiles.close();
      expect(rig.ledger.live, 0);
    });
  });

  testWidgets('a fast fling cancels everything that left the view', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final rig = _Rig(slots: 2, honorsCancel: true);
      var started = 0;
      for (var step = 0; step < 10; step++) {
        // Each "frame" the window moves on by two tiles.
        rig.scheduler.update([_want(step * 2), _want(step * 2 + 1)]);
        await rig.flush();
        started = rig.handle.calls.length;
      }
      final cancelled = rig.handle.calls.where((c) => c.token!.isCancelled);
      expect(cancelled.length, greaterThanOrEqualTo(started - 2));
      // Only the current window may still be live.
      final live = rig.handle.calls.where((c) => !c.token!.isCancelled);
      expect(live.map((c) => c.request.region.left ~/ 512).toSet(), {18, 19});
      rig.scheduler.dispose();
    });
  });

  testWidgets('onlyBase (a fling) starts only base images', (tester) async {
    await tester.runAsync(() async {
      final rig = _Rig(slots: 4);
      rig.scheduler.update([
        _want(0, rank: 0, base: true),
        _want(1),
        _want(2),
      ], onlyBase: true);
      await rig.flush();
      expect(rig.handle.calls.length, 1);
      expect(rig.handle.calls.single.request.priority, TilePriority.thumbnail);
      // The fling ends: tiles are started too.
      rig.scheduler.update([_want(0, rank: 0, base: true), _want(1), _want(2)]);
      await rig.flush();
      expect(rig.handle.calls.length, 3);
      rig.handle.calls.first.result.complete(await _tile());
      await rig.flush();
      expect(rig.thumbs.length, 1, reason: 'bases go to the thumbnail cache');
      expect(rig.tiles.length, 0);
      for (final c in rig.handle.calls.toList()) {
        if (!c.result.isCompleted) c.result.complete(await _tile());
      }
      await rig.flush();
      expect(rig.tiles.length, 2);
      rig.scheduler.dispose();
      rig.tiles.close();
      rig.thumbs.close();
    });
  });

  testWidgets('cached tiles are not rendered again', (tester) async {
    await tester.runAsync(() async {
      final rig = _Rig();
      rig.scheduler.update([_want(0)]);
      await rig.flush();
      rig.handle.calls.single.result.complete(await _tile());
      await rig.flush();
      rig.scheduler.update([_want(0)]);
      await rig.flush();
      expect(rig.handle.calls.length, 1);
      rig.scheduler.dispose();
      rig.tiles.close();
    });
  });

  testWidgets('failures back off, are retried, then given up on', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final rig = _Rig(backoff: const Duration(milliseconds: 20));
      rig.handle.failuresLeft = 100;
      rig.scheduler.update([_want(0)]);
      await rig.flush();
      expect(rig.handle.attempts, 1);
      expect(rig.scheduler.hasFailed(_key(0)), isTrue);
      expect(rig.scheduler.hasGivenUp(_key(0)), isFalse);
      // Not retried before the backoff (20 ms) has passed.
      expect(rig.handle.attempts, 1);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(rig.handle.attempts, 3, reason: 'two retries, doubling the delay');
      expect(rig.scheduler.hasGivenUp(_key(0)), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(rig.handle.attempts, 3, reason: 'given up');
      // Leaving the view forgets the failure: it is tried again on return.
      rig.scheduler.update(const []);
      rig.handle.failuresLeft = 0;
      rig.scheduler.update([_want(0)]);
      await rig.flush();
      expect(rig.handle.calls.length, 1);
      rig.handle.calls.single.result.complete(await _tile());
      await rig.flush();
      expect(rig.tiles.contains(_key(0)), isTrue);
      expect(rig.scheduler.hasFailed(_key(0)), isFalse);
      rig.scheduler.dispose();
      rig.tiles.close();
    });
  });

  testWidgets('pixel tiles are uploaded; dispose cancels and drops results', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final rig = _Rig();
      rig.scheduler.update([_want(0), _want(1)]);
      await rig.flush();
      rig.handle.calls[0].result.complete(
        PixelTile(pixels: Uint8List(2 * 2 * 4), width: 2, height: 2),
      );
      await rig.flush();
      expect(rig.tiles.length, 1);
      expect(rig.changes, greaterThan(0));
      final second = rig.handle.calls[1];
      rig.scheduler.dispose();
      expect(second.token!.isCancelled, isTrue);
      final late = (await _tile()) as ImageTile;
      second.result.complete(late);
      await rig.flush();
      expect(late.image.debugDisposed, isTrue);
      expect(rig.tiles.length, 1);
      rig.tiles.close();
      expect(rig.ledger.live, 0);
    });
  });
}
