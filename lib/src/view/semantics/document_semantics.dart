import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import '../../api/parts.dart';
import '../strings.dart';
import '../viewport/viewport_controller.dart';

/// The accessibility tree of the document: a root node ("Document, page 3 of
/// 12") with next/previous/zoom actions and, while a screen reader is on, one
/// node per visible part. Part changes are announced, debounced.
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

  @override
  State<DocumentSemantics> createState() => _DocumentSemanticsState();
}

class _DocumentSemanticsState extends State<DocumentSemantics> {
  Timer? _announceTimer;
  int _lastAnnounced = -1;

  @override
  void initState() {
    super.initState();
    widget.viewport.owner.currentPartListenable.addListener(_onPart);
    _lastAnnounced = widget.viewport.owner.currentPart;
  }

  @override
  void dispose() {
    widget.viewport.owner.currentPartListenable.removeListener(_onPart);
    _announceTimer?.cancel();
    super.dispose();
  }

  void _onPart() {
    if (!widget.announce || !mounted) return;
    _announceTimer?.cancel();
    _announceTimer = Timer(const Duration(milliseconds: 500), () {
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
          },
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              widget.child,
              if (screenReader)
                Positioned.fill(
                  child: ListenableBuilder(
                    listenable: widget.viewport,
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
          Positioned.fromRect(
            rect: geo.partBounds(i),
            child: Semantics(
              container: true,
              label: widget.strings.partLabel(parts[i]),
              child: const SizedBox.expand(),
            ),
          ),
      ],
    );
  }
}
