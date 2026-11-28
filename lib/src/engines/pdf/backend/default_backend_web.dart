import 'pdf_backend.dart';
import 'pdfjs_interop.dart';
import 'web_backend.dart';

/// The render backend for this platform: pdf.js, loaded lazily from the
/// package's web-only assets.
PdfRenderBackend createDefaultPdfBackend() =>
    WebPdfBackend(bridge: JsPdfJsBridge());
