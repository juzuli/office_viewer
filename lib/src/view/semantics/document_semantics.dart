import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import '../../api/parts.dart';
import '../../api/text.dart';
import '../strings.dart';
import '../viewport/viewport_controller.dart';
import '../viewport/viewport_transform.dart' show DocumentGeometry;

/// The accessibility tree of the document: a root node ("Document, page 3 of
/// 12") with next/previous/zoom actions and, while a screen reader is on, one
/// node per visible part with one node per paragraph inside it once the
/// part's text has loaded. Part changes are announced, debounced.
///
/// The paragraph nodes follow the view **when it settles**, not every frame of
/// a pan or pinch: the semantics tree is rebuilt about 150 ms after the
/// transform stops changing, and a part's text is loaded only while a screen
/// reader is running.
class DocumentSemantics extends StatefulWidget {
  const DocumentSemantics({
    super.key,
    required this.viewport,
    required this.strings,
    required this.announce,
    required this.child,
  });

  final ViewportController viewport;
  final OfficeViewerStrings strings;

  /// Whether to announce part changes.
  final bool announce;
  final Widget child;

  /// How long a part change must be quiet before it is announced.
  static const Duration announceDebounce = Duration(milliseconds: 400);

  /// How long the transform must be still before the paragraph nodes follow.
  static const Duration settleDelay = Duration(milliseconds: 150);

  /// At most this many paragraph nodes per part (a sheet can have thousands
  /// of rows).
  static const int maxParagraphsPerPart = 120;

  @override
  State<DocumentSemantics> createState() => _DocumentSemanticsState();
}

class _Paragraph {
  const _Paragraph(this.label, this.rect);
  final String label;
  final Rect rect;
}

class _DocumentSemanticsState extends State<DocumentSemantics> {
  Timer? _announceTimer;
  Timer? _settleTimer;
  int _lastAnnounced = -1;
  bool _screenReader = false;

  // Paragraphs per part, with the part revision they were built for.
  final Map<int, ({int revision, List<_Paragraph> paragraphs})> _paragraphs =
      {};
  final Set<int> _loading = {};
  final ValueNotifier<int> _tick = ValueNotifier(0);
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    final owner = widget.viewport.owner;
    owner.currentPartListenable.addListener(_onPart);
    owner.statusListenable.addListener(_onDocument);
    widget.viewport.addListener(_onViewport);
    _lastAnnounced = owner.currentPart;
  }

  @override
  void dispose() {
    final owner = widget.viewport.owner;
    owner.currentPartListenable.removeListener(_onPart);
    owner.statusListenable.removeListener(_onDocument);
    widget.viewport.removeListener(_onViewport);
    _announceTimer?.cancel();
    _settleTimer?.cancel();
    _tick.dispose();
    super.dispose();
  }

  void _onDocument() {
    _generation++;
    _paragraphs.clear();
    _loading.clear();
  }

  void _onViewport() {
    if (!_screenReader) return;
    _settleTimer?.cancel();
    _settleTimer = Timer(DocumentSemantics.settleDelay, () {
      if (mounted) _tick.value++;
    });
  }

  void _onPart() {
    if (!widget.announce || !mounted) return;
    _announceTimer?.cancel();
    _announceTimer = Timer(DocumentSemantics.announceDebounce, () {
      if (!mounted) return;
      final owner = widget.viewport.owner;
      final index = owner.currentPart;
      if (index == _lastAnnounced || index >= owner.parts.length) return;
      _lastAnnounced = index;
      if (!MediaQuery.accessibleNavigationOf(context)) return;
      final part = owner.parts[index];
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          widget.strings.documentLabel(
            part.kind,
            index + 1,
            owner.parts.length,
          ),
          Directionality.of(context),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.viewport.owner;
    final strings = widget.strings;
    final screenReader = MediaQuery.accessibleNavigationOf(context);
    _screenReader = screenReader;
    return ListenableBuilder(
      listenable: Listenable.merge([
        owner.currentPartListenable,
        owner.partsListenable,
        owner.zoomListenable,
      ]),
      builder: (context, _) {
        final parts = owner.parts;
        final current = owner.currentPart;
        final kind = parts.isEmpty
            ? PartKind.page
            : parts[current.clamp(0, parts.length - 1)].kind;
        final zoom = owner.zoom;
        return Semantics(
          container: true,
          explicitChildNodes: true,
          label: parts.isEmpty
              ? null
              : strings.documentLabel(kind, current + 1, parts.length),
          value: '${zoom.percent.round()}%',
          onIncrease: zoom.canZoomIn ? owner.zoomIn : null,
          onDecrease: zoom.canZoomOut ? owner.zoomOut : null,
          increasedValue: '${(zoom.percent * 1.25).round()}%',
          decreasedValue: '${(zoom.percent / 1.25).round()}%',
          customSemanticsActions: {
            if (owner.hasNext)
              CustomSemanticsAction(label: strings.nextPartAction):
                  owner.nextPart,
            if (owner.hasPrevious)
              CustomSemanticsAction(label: strings.previousPartAction):
                  owner.previousPart,
            if (zoom.canZoomIn)
              CustomSemanticsAction(label: strings.zoomInAction): owner.zoomIn,
            if (zoom.canZoomOut)
              CustomSemanticsAction(label: strings.zoomOutAction):
                  owner.zoomOut,
          },
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              widget.child,
              if (screenReader)
                Positioned.fill(
                  child: ListenableBuilder(
                    listenable: _tick,
                    builder: (context, _) => _partNodes(context),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _partNodes(BuildContext context) {
    final geo = widget.viewport.geometry;
    final range = geo?.visibleParts();
    if (geo == null || range == null) return const SizedBox.shrink();
    final parts = widget.viewport.parts;
    return Stack(
      children: [
        for (var i = range.$1; i <= range.$2 && i < parts.length; i++)
          _partNode(i, parts[i], geo),
      ],
    );
  }

  Widget _partNode(int index, PartInfo part, DocumentGeometry geo) {
    final bounds = geo.partBounds(index);
    final paragraphs = _paragraphsOf(index, part);
    return Positioned.fromRect(
      key: ValueKey('office-semantics-part-$index'),
      rect: bounds,
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: widget.strings.partLabel(part),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            const SizedBox.expand(),
            for (final p in paragraphs)
              Positioned.fromRect(
                rect: geo
                    .partRectToViewport(index, p.rect)
                    .shift(-bounds.topLeft),
                child: Semantics(
                  container: true,
                  label: p.label,
                  child: const SizedBox.expand(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The paragraph nodes of [index]: those built already, and a load started
  /// for the rest (the nodes appear when the load completes).
  List<_Paragraph> _paragraphsOf(int index, PartInfo part) {
    final hit = _paragraphs[index];
    if (hit != null && hit.revision == part.revision) return hit.paragraphs;
    if (_loading.add(index)) {
      final generation = _generation;
      final owner = widget.viewport.owner;
      unawaited(
        owner
            .loadPartText(index)
            .then((text) {
              _loading.remove(index);
              if (!mounted || generation != _generation || text == null) {
                return;
              }
              _paragraphs[index] = (
                revision: part.revision,
                paragraphs: paragraphsOf(text),
              );
              _tick.value++;
            })
            .catchError((Object _) {
              _loading.remove(index);
            }),
      );
    }
    return hit?.paragraphs ?? const [];
  }

  /// Groups the fragments of [text] by paragraph into labelled rectangles.
  static List<_Paragraph> paragraphsOf(PartText text) {
    final out = <_Paragraph>[];
    var i = 0;
    final fragments = text.fragments;
    while (i < fragments.length &&
        out.length < DocumentSemantics.maxParagraphsPerPart) {
      final id = fragments[i].paragraph;
      var start = fragments[i].start;
      var end = fragments[i].end;
      var rect = fragments[i].bounds;
      var j = i + 1;
      while (j < fragments.length && fragments[j].paragraph == id) {
        end = fragments[j].end;
        start = start < fragments[j].start ? start : fragments[j].start;
        rect = rect.expandToInclude(fragments[j].bounds);
        j++;
      }
      final label = text.text
          .substring(start, end)
          .replaceAll('\t', ', ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (label.isNotEmpty) out.add(_Paragraph(label, rect));
      i = j;
    }
    return out;
  }
}
