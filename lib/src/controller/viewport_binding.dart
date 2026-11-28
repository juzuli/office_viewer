import 'dart:ui';

import 'package:meta/meta.dart';

/// What the controller needs from the view that displays it. Exactly one
/// view attaches per controller. `@internal`: only the view implements it.
@internal
abstract interface class OfficeViewportBinding {
  /// Logical pixels per point at which [part] exactly fits the viewport
  /// width, or null before the first layout.
  double? fitWidthScale(int part);

  /// Logical pixels per point at which all of [part] fits the viewport.
  double? fitPageScale(int part);

  /// Brings [rect] (part points) of [part] into view. [rect] null means the
  /// top of the part.
  void revealRect(int part, Rect? rect);
}
