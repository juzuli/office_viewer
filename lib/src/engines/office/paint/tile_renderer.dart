import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../../api/cancellation.dart';
import '../../../api/tiles.dart';
import '../model/display_list.dart';
import 'display_list_painter.dart';
import 'image_store.dart';
import 'prepared_part.dart';
import 'ui_scheduler.dart';

/// Records one tile of a part and returns it as an [ImageTile]
/// (`Picture.toImage`, no `toByteData`, no per-pixel work in Dart).
///
/// A render goes through three stages so a burst of tiles never blocks a
/// frame: *prepare* (native paths/paragraphs for the visible ops, time-sliced
/// with event-loop yields), *record* (one scheduled task, drawing only
/// prepared objects) and *rasterise* (`toImage`, on the raster thread). At
/// most [maxConcurrent] renders run at once; others queue.
class TileRenderer {
  TileRenderer({this.maxConcurrent = 2});

  final int maxConcurrent;

  int _running = 0;
  final Queue<Completer<void>> _waiting = Queue();
  int _inFlight = 0;

  /// Renders in progress or queued.
  int get inFlight => _inFlight;

  /// Highest number of renders that ran at the same moment (tests).
  int peakConcurrency = 0;

  /// Renders [region] (part points) of a display-list part at [scale].
  Future<ImageTile> renderDisplayList({
    required PreparedPart prepared,
    required ui.Rect region,
    required double scale,
    ImageStore? images,
    CancellationToken? cancel,
  }) {
    final ops = prepared.display.ops;
    return renderCustom(
      region: region,
      scale: scale,
      images: images,
      cancel: cancel,
      imageRefs: () => DisplayListPainter.collectImages(ops, region),
      prepare: (c) => prepared.prepare(region, cancelled: c),
      paint: (canvas, leases) => DisplayListPainter(
        prepared: prepared,
        images: leases,
      ).paint(canvas, ops, region),
      pin: prepared.pin,
      unpin: prepared.unpin,
    );
  }

  /// The general form, also used by the sheet painter.
  Future<ImageTile> renderCustom({
    required ui.Rect region,
    required double scale,
    required Future<void> Function(bool Function() cancelled) prepare,
    required void Function(ui.Canvas canvas, Map<ImageRef, ImageLease> images)
    paint,
    Map<ImageRef, double> Function()? imageRefs,
    ImageStore? images,
    CancellationToken? cancel,
    void Function()? pin,
    void Function()? unpin,
  }) async {
    _inFlight++;
    final leases = <ImageRef, ImageLease>{};
    var pinned = false;
    try {
      await _acquire();
      try {
        cancel?.throwIfCancelled();
        pin?.call();
        pinned = true;
        final s = scale.clamp(0.05, 4.0);
        final w = math.max(1, (region.width * s).ceil());
        final h = math.max(1, (region.height * s).ceil());

        bool cancelled() => cancel?.isCancelled ?? false;
        await prepare(cancelled);
        cancel?.throwIfCancelled();

        if (images != null && imageRefs != null) {
          final wanted = imageRefs();
          await Future.wait([
            for (final e in wanted.entries)
              images.resolve(e.key, (e.value * s).ceil()).then((l) {
                leases[e.key] = l;
              }),
          ]);
          cancel?.throwIfCancelled();
        }

        final picture = await UiScheduler.run(() {
          final recorder = ui.PictureRecorder();
          final canvas = ui.Canvas(
            recorder,
            ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
          );
          canvas.scale(s);
          canvas.translate(-region.left, -region.top);
          paint(canvas, leases);
          return recorder.endRecording();
        }, label: 'office.tile.record');

        ui.Image image;
        try {
          image = await picture.toImage(w, h);
        } finally {
          picture.dispose();
        }
        if (cancel?.isCancelled ?? false) {
          image.dispose();
          cancel!.throwIfCancelled();
        }
        return ImageTile(image);
      } finally {
        if (pinned) unpin?.call();
        for (final l in leases.values) {
          l.release();
        }
        _release();
      }
    } finally {
      _inFlight--;
    }
  }

  Future<void> _acquire() async {
    if (_running < maxConcurrent) {
      _running++;
      peakConcurrency = math.max(peakConcurrency, _running);
      return;
    }
    final c = Completer<void>();
    _waiting.add(c);
    await c.future;
    peakConcurrency = math.max(peakConcurrency, _running);
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      // Hand the slot straight to the next waiter.
      _waiting.removeFirst().complete();
    } else {
      _running--;
    }
  }
}
