import 'package:flutter/gestures.dart'
    show DragStartBehavior, PointerDeviceKind, PointerDownEvent;
import 'package:flutter/widgets.dart';

import 'viewport_controller.dart';

/// What the gesture layer needs from text selection. The viewport routes the
/// pointer to it instead of panning when a drag starts over text (mouse) or
/// on a selection handle (touch).
abstract interface class SelectionGestureSink {
  /// True while a selection handle is being dragged (the view must not pan).
  bool get draggingHandle;

  /// A pointer went down. Returns true when the drag that may follow selects
  /// text (mouse over text) and so must not pan the view.
  bool pointerDown(PointerDownEvent event);

  /// A secondary-button press (a context menu).
  void secondaryDown(Offset position);

  /// Whether a double tap at [position] selects a word instead of zooming.
  bool suppressDoubleTapZoom(Offset position);

  void dragStart(Offset position);
  void dragUpdate(Offset position);
  void dragEnd();

  /// Any pointer lifted: end a selection drag.
  void pointerUp();

  void longPressStart(Offset position);
  void longPressMove(Offset position);
  void longPressEnd();
}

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
    this.selection,
    this.doubleTapEnabled = true,
  });

  final ViewportController viewport;
  final Widget child;

  /// A single tap at a viewport position (after the double-tap window when
  /// double-tap zoom is on).
  final ValueChanged<Offset>? onTap;

  /// A long press (extra to [selection]'s own handling).
  final ValueChanged<Offset>? onLongPressStart;

  /// Text selection. When set, a mouse drag that starts over text selects it,
  /// a long press selects a word and a double click selects a word.
  final SelectionGestureSink? selection;

  /// Whether double-tap zooms.
  final bool doubleTapEnabled;

  @override
  State<DocumentGestures> createState() => _DocumentGesturesState();
}

class _DocumentGesturesState extends State<DocumentGestures> {
  final Map<int, Offset> _down = {};
  Offset? _baseline;
  int _pointers = 0;

  // The current drag selects text (or drags a handle): the view does not pan.
  bool _selecting = false;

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
        final sink = widget.selection;
        if (sink != null) _selecting = _down.length == 1 && sink.pointerDown(e);
      },
      onPointerMove: (e) {
        if (_down.containsKey(e.pointer)) _down[e.pointer] = e.localPosition;
      },
      onPointerUp: (e) {
        _down.remove(e.pointer);
        _baseline = _centroid();
        _selecting = false;
        widget.selection?.pointerUp();
      },
      onPointerCancel: (e) {
        _down.remove(e.pointer);
        _baseline = _centroid();
        _selecting = false;
        widget.selection?.pointerUp();
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onScaleStart: (d) {
          if (_selecting || (widget.selection?.draggingHandle ?? false)) {
            _selecting = true;
            widget.selection?.dragStart(d.localFocalPoint);
            return;
          }
          _pointers = d.pointerCount;
          final trackpad = d.kind == PointerDeviceKind.trackpad;
          vp.interactionStart(
            trackpad ? d.localFocalPoint : (_baseline ?? d.localFocalPoint),
          );
        },
        onScaleUpdate: (d) {
          if (_selecting) {
            widget.selection?.dragUpdate(d.localFocalPoint);
            return;
          }
          if (d.pointerCount != _pointers) {
            _pointers = d.pointerCount;
            vp.interactionRebase(d.localFocalPoint);
          }
          vp.interactionUpdate(focal: d.localFocalPoint, scale: d.scale);
        },
        onScaleEnd: (d) {
          if (_selecting) {
            _selecting = false;
            widget.selection?.dragEnd();
            return;
          }
          vp.interactionEnd(d.velocity.pixelsPerSecond);
        },
        onDoubleTapDown: widget.doubleTapEnabled
            ? (d) {
                if (widget.selection?.suppressDoubleTapZoom(d.localPosition) ??
                    false) {
                  return;
                }
                vp.toggleZoomAt(d.localPosition);
              }
            : null,
        onDoubleTap: widget.doubleTapEnabled ? () {} : null,
        onTapUp: widget.onTap == null
            ? null
            : (d) => widget.onTap!(d.localPosition),
        onLongPressStart:
            widget.onLongPressStart == null && widget.selection == null
            ? null
            : (d) {
                widget.selection?.longPressStart(d.localPosition);
                widget.onLongPressStart?.call(d.localPosition);
              },
        onLongPressMoveUpdate: widget.selection == null
            ? null
            : (d) => widget.selection!.longPressMove(d.localPosition),
        onLongPressEnd: widget.selection == null
            ? null
            : (d) => widget.selection!.longPressEnd(),
        child: widget.child,
      ),
    );
  }
}
