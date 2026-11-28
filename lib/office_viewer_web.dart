import 'package:flutter_web_plugins/flutter_web_plugins.dart' show Registrar;

/// Web plugin entry point (declared in `pubspec.yaml`).
///
/// office_viewer has no web plugin code: pdf.js is loaded lazily from the
/// package's web-only assets by the PDF engine on the first PDF open. The
/// class exists because Flutter's web plugin registry expects one.
class OfficeViewerWeb {
  const OfficeViewerWeb._();

  /// Called by the generated web plugin registrant. Nothing to register.
  static void registerWith(Registrar registrar) {}
}
