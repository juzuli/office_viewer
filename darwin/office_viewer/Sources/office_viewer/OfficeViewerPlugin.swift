#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif

/// Apple side of office_viewer (shared by iOS and macOS): registers the PDF
/// render backend (`CGPDFBackend`, CoreGraphics) on the Pigeon channel defined
/// in `pigeons/pdf_api.dart`.
public class OfficeViewerPlugin: NSObject, FlutterPlugin {
  private let backend = CGPDFBackend()

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    let instance = OfficeViewerPlugin()
    PdfHostApiSetup.setUp(binaryMessenger: messenger, api: instance.backend)
    registrar.publish(instance)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    PdfHostApiSetup.setUp(binaryMessenger: messenger, api: nil)
  }
}
