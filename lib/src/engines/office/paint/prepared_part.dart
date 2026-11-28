import 'dart:ui' as ui;

import '../fonts/font_registry.dart';
import '../model/display_list.dart';
import '../model/path_data.dart';
import '../ooxml/drawing/charts/chart_painter.dart';
import 'text_layout.dart';
import 'ui_scheduler.dart';
import 'visibility.dart';

/// The UI-isolate, native-object form of a part's display list: `ui.Path`s,
/// laid-out `ui.Paragraph`s and chart ops, built **lazily** (only for ops
/// that meet a requested region) and kept in the `PreparedPartCache` LRU.
///
/// Nothing here crosses an isolate boundary.
class PreparedPart {
  PreparedPart(this.display, this.fonts);

  final DisplayList display;
  final FontRegistry fonts;

  final Map<PathData, ui.Path> _paths = Map.identity();
  final Map<TextOp, LaidOutBlock> _text = Map.identity();
  final Map<ChartOp, List<DisplayOp>> _charts = Map.identity();
  final Map<List<DisplayOp>, PreparedPart> _chartParts = Map.identity();

  int _bytes = 0;
  int _pins = 0;
  bool _evicted = false;
  bool _disposed = false;

  /// How many text blocks were laid out (tests: nothing is laid out at open).
  int get laidOutCount => _text.length;

  /// Estimated native memory held right now.
  int get estimatedBytes => _bytes + 256;

  bool get isDisposed => _disposed;

  ui.Path pathFor(PathData data) {
    final cached = _paths[data];
    if (cached != null) return cached;
    final p = ui.Path();
    final c = data.coords;
    var i = 0;
    for (final verb in data.verbs) {
      switch (verb) {
        case PathVerb.moveTo:
          p.moveTo(c[i], c[i + 1]);
          i += 2;
        case PathVerb.lineTo:
          p.lineTo(c[i], c[i + 1]);
          i += 2;
        case PathVerb.quadTo:
          p.quadraticBezierTo(c[i], c[i + 1], c[i + 2], c[i + 3]);
          i += 4;
        case PathVerb.cubicTo:
          p.cubicTo(c[i], c[i + 1], c[i + 2], c[i + 3], c[i + 4], c[i + 5]);
          i += 6;
        case PathVerb.close:
          p.close();
      }
    }
    _paths[data] = p;
    _bytes += data.byteSize * 2;
    return p;
  }

  LaidOutBlock layoutFor(TextOp op) {
    final cached = _text[op];
    if (cached != null) return cached;
    final laid = layoutTextBlock(op.block, op.bounds.width, fonts);
    _text[op] = laid;
    _bytes += laid.estimatedBytes;
    return laid;
  }

  /// The ops of a chart (parsed once into the model, painted into ops once).
  List<DisplayOp> chartOps(ChartOp op) {
    final cached = _charts[op];
    if (cached != null) return cached;
    final ops = const ChartPainter().paint(op.model, op.bounds.size);
    _charts[op] = ops;
    _bytes += op.model.byteSize * 4;
    return ops;
  }

  /// Prepared state of the chart's own ops (its text), created on demand.
  PreparedPart chartPart(List<DisplayOp> chartOps) => _chartParts.putIfAbsent(
    chartOps,
    () => PreparedPart(DisplayList(ops: chartOps, size: ui.Size.zero), fonts),
  );

  /// Prepares everything visible in [region], yielding to the event loop
  /// whenever a slice exceeds the budget, so preparing a big part never blocks
  /// a frame.
  Future<void> prepare(ui.Rect region, {bool Function()? cancelled}) async {
    final visible = <DisplayOp>[];
    walkVisible(display.ops, region, visible.add);
    final sw = Stopwatch()..start();
    for (final op in visible) {
      if (cancelled?.call() ?? false) return;
      if (_disposed) return;
      switch (op) {
        case PathOp(:final path):
          pathFor(path);
        case TextOp():
          layoutFor(op);
        case ChartOp():
          final ops = chartOps(op);
          final sub = chartPart(ops);
          final local = op.bounds.shift(-op.bounds.topLeft);
          await sub.prepare(local, cancelled: cancelled);
        case FillRectOp():
        case ImageOp():
        case GroupOp():
          break;
      }
      await UiScheduler.yieldIfNeeded(sw);
    }
  }

  void pin() => _pins++;

  void unpin() {
    _pins--;
    if (_evicted && _pins <= 0) dispose();
  }

  /// Called by the cache on eviction: disposed now, or when the last render
  /// that uses it finishes.
  void retire() {
    _evicted = true;
    if (_pins <= 0) dispose();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final b in _text.values) {
      b.dispose();
    }
    _text.clear();
    _paths.clear();
    for (final c in _chartParts.values) {
      c.dispose();
    }
    _chartParts.clear();
    _charts.clear();
  }
}
