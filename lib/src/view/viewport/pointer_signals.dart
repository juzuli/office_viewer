import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'viewport_controller.dart';

/// Mouse wheel and trackpad scroll: the wheel pans (Shift swaps the axis);
/// Ctrl/Cmd + wheel zooms around the pointer. Pinch events from platforms
/// that send them as [PointerScaleEvent] zoom too.
class DocumentPointerSignals extends StatelessWidget {
  const DocumentPointerSignals({
    super.key,
    required this.viewport,
    required this.child,
  });

  final ViewportController viewport;
  final Widget child;

  /// How strongly one wheel pixel zooms: `exp(-dy / wheelZoomDivisor)`.
  static const double wheelZoomDivisor = 240;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (event) {
        if (!viewport.options.wheelEnabled) return;
        if (event is PointerScrollEvent) {
          GestureBinding.instance.pointerSignalResolver.register(
            event,
            (e) => _scroll(e as PointerScrollEvent),
          );
        } else if (event is PointerScaleEvent) {
          GestureBinding.instance.pointerSignalResolver.register(
            event,
            (e) => viewport.zoomByFactor(
              (e as PointerScaleEvent).scale,
              e.localPosition,
            ),
          );
        }
      },
      child: child,
    );
  }

  void _scroll(PointerScrollEvent e) {
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      final dy = e.scrollDelta.dy;
      if (dy == 0) return;
      viewport.zoomByFactor(math.exp(-dy / wheelZoomDivisor), e.localPosition);
      return;
    }
    if (!viewport.panEnabled) return;
    var d = e.scrollDelta;
    if (keyboard.isShiftPressed && d.dx == 0) d = Offset(d.dy, 0);
    viewport.scrollBy(d);
  }
}
