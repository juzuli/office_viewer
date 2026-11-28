import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/widgets.dart';

import 'viewport_controller.dart';

/// Touch, stylus, mouse and trackpad gestures for the viewport.
///
/// One scale recogniser handles pan, pinch and trackpad pan/zoom, so a pinch
/// is never stolen by an inner scrollable. Double-tap reports its position.
///
/// The recogniser reports the scale and focal point relative to the moment
/// the fingers touched down, but announces its start only once the slop was
/// crossed; this widget remembers where the fingers were at touch-down so
/// the content follows them 1:1 from the very first pixel.
class DocumentGestures extends StatefulWidget {
  const DocumentGestures({
    super.key,
    required this.viewport,
    required this.child,
    this.onTap,
    this.onLongPressStart,
    this.doubleTapEnabled = true,
  });

  final ViewportController viewport;
  final Widget child;

  /// A single tap at a viewport position (after the double-tap window when
  /// double-tap zoom is on).
  final ValueChanged<Offset>? onTap;

  /// A long press: the slot for touch text selection.
  final ValueChanged<Offset>? onLongPressStart;

  /// Whether double-tap zooms.
  final bool doubleTapEnabled;

  @override
  State<DocumentGestures> createState() => _DocumentGesturesState();
}

class _DocumentGesturesState extends State<DocumentGestures> {
  final Map<int, Offset> _down = {};
  Offset? _baseline;
  int _pointers = 0;

  Offset? _centroid() {
    if (_down.isEmpty) return null;
    var sum = Offset.zero;
    for (final p in _down.values) {
      sum += p;
    }
    return sum / _down.length.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final vp = widget.viewport;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.trackpad) return;
        _down[e.pointer] = e.localPosition;
        _baseline = _centroid();
      },
      onPointerMove: (e) {
        if (_down.containsKey(e.pointer)) _down[e.pointer] = e.localPosition;
      },
      onPointerUp: (e) {
        _down.remove(e.pointer);
        _baseline = _centroid();
      },
      onPointerCancel: (e) {
        _down.remove(e.pointer);
        _baseline = _centroid();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onScaleStart: (d) {
          _pointers = d.pointerCount;
          final trackpad = d.kind == PointerDeviceKind.trackpad;
          vp.interactionStart(
            trackpad ? d.localFocalPoint : (_baseline ?? d.localFocalPoint),
          );
        },
        onScaleUpdate: (d) {
          if (d.pointerCount != _pointers) {
            _pointers = d.pointerCount;
            vp.interactionRebase(d.localFocalPoint);
          }
          vp.interactionUpdate(focal: d.localFocalPoint, scale: d.scale);
        },
        onScaleEnd: (d) => vp.interactionEnd(d.velocity.pixelsPerSecond),
        onDoubleTapDown: widget.doubleTapEnabled
            ? (d) => vp.toggleZoomAt(d.localPosition)
            : null,
        onDoubleTap: widget.doubleTapEnabled ? () {} : null,
        onTapUp: widget.onTap == null
            ? null
            : (d) => widget.onTap!(d.localPosition),
        onLongPressStart: widget.onLongPressStart == null
            ? null
            : (d) => widget.onLongPressStart!(d.localPosition),
        child: widget.child,
      ),
    );
  }
}
