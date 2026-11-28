import 'dart:ui';

import 'package:meta/meta.dart';

import 'zoom.dart';

/// What the controller needs from the view that displays it. Exactly one
/// view attaches per controller. `@internal`: only the view implements it.
///
/// The view reports back through `OfficeDocumentController.viewportPartChanged`
/// and `viewportZoomChanged`.
@internal
abstract interface class OfficeViewportBinding {
  /// Scrolls (animated unless reduced motion is on) so [part] is in view.
  void goToPart(int part);

  /// Brings [rect] (part points) of [part] into view. [rect] null means the
  /// top of the part.
  void revealRect(int part, Rect? rect);

  /// Zooms to [level]; [focalPoint] (viewport coordinates) stays put.
  void setZoom(ZoomLevel level, {Offset? focalPoint});

  /// The point of the current part (part points) at the viewport's top-left,
  /// or null before the first layout. Used for `OfficeViewState.position`.
  Offset? get viewPosition;
}
