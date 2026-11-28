#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif

/// Apple side of office_viewer (shared by iOS and macOS).
///
/// An empty stub in 0.1.0-dev.1: documents render through Dart (and, for PDF,
/// the temporary pdfrx adapter). The CoreGraphics PDF render backend arrives
/// in a later phase; no channels are registered yet.
public class OfficeViewerPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    // Nothing to register yet.
  }
}
