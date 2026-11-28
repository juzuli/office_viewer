import 'native_backend.dart';
import 'pdf_backend.dart';

/// The render backend for this platform: the OS renderer behind the Pigeon
/// channel (Android, Apple, Windows).
PdfRenderBackend createDefaultPdfBackend() => NativePdfBackend();
