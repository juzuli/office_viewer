import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../api/text.dart';
import '../../controller/document_controller.dart';
import '../viewport/viewport_controller.dart';

/// Paints search hits and the text selection over the tiles, in viewport
/// coordinates through the viewport's geometry. Interaction (dragging
/// handles, the toolbar) is layered on by the selection gestures.
class HighlightLayer extends StatefulWidget {
  const HighlightLayer({
    super.key,
    required this.viewport,
    this.hitColor = const Color(0x66FFD600),
    this.currentHitColor = const Color(0x99FF9100),
    this.selectionColor = const Color(0x553B82F6),
  });

  final ViewportController viewport;
  final Color hitColor;
  final Color currentHitColor;
  final Color selectionColor;

  @override
  State<HighlightLayer> createState() => _HighlightLayerState();
}

class _HighlightLayerState extends State<HighlightLayer> {
  final Map<int, PartText> _texts = {};
  final Set<int> _loading = {};
  final ValueNotifier<int> _repaint = ValueNotifier(0);
  int _generation = 0;

  OfficeDocumentController get _owner => widget.viewport.owner;

  @override
  void initState() {
    super.initState();
    widget.viewport.addListener(_onChange);
    _owner.search.addListener(_onChange);
    _owner.selectionListenable.addListener(_onSelection);
    _owner.statusListenable.addListener(_onDocument);
  }

  @override
  void dispose() {
    widget.viewport.removeListener(_onChange);
    _owner.search.removeListener(_onChange);
    _owner.selectionListenable.removeListener(_onSelection);
    _owner.statusListenable.removeListener(_onDocument);
    _repaint.dispose();
    super.dispose();
  }

  void _onDocument() {
    _generation++;
    _texts.clear();
    _loading.clear();
  }

  void _onSelection() {
    _ensureTexts();
    _repaint.value++;
  }

  void _onChange() {
    if (_owner.selection != null) _ensureTexts();
    _repaint.value++;
  }

  void _ensureTexts() {
    final sel = _owner.selection;
    final geo = widget.viewport.geometry;
    if (sel == null || sel.isCollapsed || geo == null) return;
    final range = geo.visibleParts();
    if (range == null) return;
    final generation = _generation;
    for (var i = range.$1; i <= range.$2; i++) {
      if (i < sel.start.part || i > sel.end.part) continue;
      if (_texts.containsKey(i) || !_loading.add(i)) continue;
      unawaited(
        _owner.loadPartText(i).then((text) {
          _loading.remove(i);
          if (!mounted || generation != _generation || text == null) return;
          _texts[i] = text;
          _repaint.value++;
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        size: Size.infinite,
        painter: _HighlightPainter(
          viewport: widget.viewport,
          owner: _owner,
          texts: _texts,
          repaint: _repaint,
          hitColor: widget.hitColor,
          currentHitColor: widget.currentHitColor,
          selectionColor: widget.selectionColor,
        ),
      ),
    );
  }
}

class _HighlightPainter extends CustomPainter {
  _HighlightPainter({
    required this.viewport,
    required this.owner,
    required this.texts,
    required this.hitColor,
    required this.currentHitColor,
    required this.selectionColor,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final ViewportController viewport;
  final OfficeDocumentController owner;
  final Map<int, PartText> texts;
  final Color hitColor;
  final Color currentHitColor;
  final Color selectionColor;

  @override
  void paint(Canvas canvas, Size size) {
    final geo = viewport.geometry;
    if (geo == null) return;
    final range = geo.visibleParts();
    if (range == null) return;
    final search = owner.search;
    final byPart = search.hitsByPart;
    final current = search.currentHit;
    final sel = owner.selection;
    final hitPaint = Paint()..color = hitColor;
    final currentPaint = Paint()..color = currentHitColor;
    final selPaint = Paint()..color = selectionColor;
    for (var i = range.$1; i <= range.$2; i++) {
      final hits = byPart[i];
      if (hits != null) {
        for (final hit in hits) {
          final paint = identical(hit, current) ? currentPaint : hitPaint;
          for (final r in hit.rects) {
            canvas.drawRect(geo.partRectToViewport(i, r), paint);
          }
        }
      }
      if (sel != null &&
          !sel.isCollapsed &&
          i >= sel.start.part &&
          i <= sel.end.part) {
        final text = texts[i];
        if (text == null) continue;
        final from = i == sel.start.part ? sel.start.offset : 0;
        final to = i == sel.end.part ? sel.end.offset : text.text.length;
        for (final r in text.rectsForRange(from, to)) {
          canvas.drawRect(geo.partRectToViewport(i, r), selPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HighlightPainter old) => false;
}
