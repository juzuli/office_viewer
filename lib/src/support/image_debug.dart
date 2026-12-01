import 'dart:ui' as ui;

/// Whether [image] was disposed, as far as debug builds can tell.
///
/// `ui.Image.debugDisposed` throws a `StateError` in release and profile
/// builds ("only available when asserts are enabled"), so production code
/// must never read it directly. This helper consults it only while asserts
/// are on and answers `false` otherwise; correctness in release builds comes
/// from ownership (image leases and the caches that dispose on eviction),
/// not from this check.
bool imageDisposedInDebug(ui.Image image) {
  var disposed = false;
  assert(() {
    disposed = image.debugDisposed;
    return true;
  }());
  return disposed;
}

/// [image.clone()], or null when the image was already disposed (a race with
/// cache eviction). `clone()` throws a `StateError` on a disposed image in
/// every build mode, unlike `debugDisposed`.
ui.Image? tryCloneImage(ui.Image image) {
  try {
    return image.clone();
  } on StateError {
    return null;
  }
}
