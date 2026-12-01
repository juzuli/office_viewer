import 'package:flutter/widgets.dart';

import '../../api/parts.dart';
import '../viewport/viewport_controller.dart';

/// Builds host content over one part. [scale] is logical pixels per point:
/// the child is sized to the part's on-screen rectangle.
typedef OfficePartOverlayBuilder = Widget Function(
  BuildContext context,
  PartInfo part,
  double scale,
);

/// Builds the content of the slot reserved for a part a progressive
/// document has not delivered yet; [index] is the part it will become.
typedef OfficePartPlaceholderBuilder = Widget Function(
  BuildContext context,
  int index,
);

/// Places host overlays over the visible parts and the placeholder in the
/// ghost slot, following the viewport.
class PartOverlayLayer extends StatelessWidget {
  const PartOverlayLayer({
    super.key,
    required this.viewport,
    this.overlayBuilder,
    this.placeholderBuilder,
  });

  final ViewportController viewport;
  final OfficePartOverlayBuilder? overlayBuilder;
  final OfficePartPlaceholderBuilder? placeholderBuilder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewport,
      builder: (context, _) {
        final geo = viewport.geometry;
        if (geo == null) return const SizedBox.shrink();
        final children = <Widget>[];
        final overlay = overlayBuilder;
        final range = overlay == null ? null : geo.visibleParts();
        if (overlay != null && range != null) {
          final parts = viewport.parts;
          for (var i = range.$1; i <= range.$2 && i < parts.length; i++) {
            final rect = geo.partBounds(i);
            children.add(
              Positioned.fromRect(
                key: ValueKey('office-overlay-$i'),
                rect: rect,
                child: ClipRect(
                  child: overlay(context, parts[i], geo.transform.scale),
                ),
              ),
            );
          }
        }
        final placeholder = placeholderBuilder;
        final ghost = geo.layout.pendingRect;
        if (placeholder != null && ghost != null) {
          children.add(
            Positioned.fromRect(
              key: const ValueKey('office-placeholder'),
              rect: geo.transform.docRectToViewport(ghost),
              child: ClipRect(
                child: placeholder(context, geo.layout.partCount),
              ),
            ),
          );
        }
        return Stack(clipBehavior: Clip.hardEdge, children: children);
      },
    );
  }
}
