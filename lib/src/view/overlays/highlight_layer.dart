import 'package:flutter/widgets.dart';

import '../../controller/document_controller.dart';
import '../viewport/viewport_controller.dart';
import 'selection_interaction.dart';

/// Paints search hits and the text selection over the tiles, in viewport
/// coordinates through the viewport's geometry. Interaction (dragging
/// handles, the toolbar) is layered on by the selection gestures.
class HighlightLayer extends StatefulWidget {
  const HighlightLayer({
    super.key,
    required this.viewport,
    required this.interaction,
    this.hitColor = const Color(0x66FFD600),
    this.currentHitColor = const Color(0x99FF9100),
    this.selectionColor = const Color(0x553B82F6),
  });

  final ViewportController viewport;

  /// Supplies the loaded text of the visible parts (selection rectangles).
  final DocumentSelectionInteraction interaction;
  final Color hitColor;
  final Color currentHitColor;
  final Color selectionColor;

  @override
  State<HighlightLayer> createState() => _HighlightLayerState();
}

class _HighlightLayerState extends State<HighlightLayer> {
  final ValueNotifier<int> _repaint = ValueNotifier(0);

  OfficeDocumentController get _owner => widget.viewport.owner;

  @override
  void initState() {
    super.initState();
    widget.viewport.addListener(_onChange);
    widget.interaction.addListener(_onChange);
    _owner.search.addListener(_onChange);
    _owner.selectionListenable.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.viewport.removeListener(_onChange);
    widget.interaction.removeListener(_onChange);
    _owner.search.removeListener(_onChange);
    _owner.selectionListenable.removeListener(_onChange);
    _repaint.dispose();
    super.dispose();
  }

  void _onChange() => _repaint.value++;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: CustomPaint(
        size: Size.infinite,
        painter: _HighlightPainter(
          viewport: widget.viewport,
          owner: _owner,
          interaction: widget.interaction,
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
    required this.interaction,
    required this.hitColor,
    required this.currentHitColor,
    required this.selectionColor,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final ViewportController viewport;
  final OfficeDocumentController owner;
  final DocumentSelectionInteraction interaction;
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
        final text = interaction.textOf(i);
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
