// Pigeon definition of the native PDF render backend channel.
//
// Regenerate with (from the repo root):
//
//   dart run pigeon --input pigeons/pdf_api.dart
//
// Pigeon is a dev-only dependency; the generated Dart, Kotlin and Swift files
// are committed (Windows: C++ for the `Windows.Data.Pdf` backend). Keep this file and
// `lib/src/engines/pdf/backend/pdf_backend.dart` in sync.
//
// Errors cross the channel as `PlatformException`s whose `code` is one of:
// `password_required`, `incorrect_password`, `corrupt`, `unsupported`,
// `limit` (the file exceeds `maxBytes`), `not_found`, `out_of_memory`,
// `cancelled`, `closed`, `bad_argument`, `unknown`.

import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/engines/pdf/backend/pdf_api.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/src/main/kotlin/io/github/juzuli/office_viewer/PdfApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'io.github.juzuli.office_viewer'),
    swiftOut: 'darwin/office_viewer/Sources/office_viewer/PdfApi.g.swift',
    cppOptions: CppOptions(namespace: 'office_viewer'),
    cppHeaderOut: 'windows/pdf_api.g.h',
    cppSourceOut: 'windows/pdf_api.g.cpp',
  ),
)
/// What the native backend can do on this device.
class PdfBackendInfo {
  PdfBackendInfo({
    required this.supportsNativePassword,
    required this.maxConcurrentRenders,
    required this.pixelFormat,
    required this.platform,
  });

  /// True when `openDocument` can unlock encrypted PDFs with a password.
  bool supportsNativePassword;

  /// How many tiles the backend renders in parallel for one document.
  int maxConcurrentRenders;

  /// Byte order of tile pixels: 0 = RGBA, 1 = BGRA (always premultiplied).
  int pixelFormat;

  /// A short backend name for logs, e.g. `android-pdfrenderer`.
  String platform;
}

/// Open request. Exactly one of [path] and [bytes] is set.
class PdfOpenRequest {
  PdfOpenRequest({this.path, this.bytes, this.password, this.maxBytes});

  /// A file the backend opens directly (no copy).
  String? path;

  /// The document in memory.
  Uint8List? bytes;

  String? password;

  /// Rejects a [path] larger than this with the `limit` code.
  int? maxBytes;
}

/// An opened document. Sizes are in points after the page rotation; the
/// rotations are the pages' own `/Rotate` (0, 90, 180 or 270), or 0 where the
/// OS does not report them.
class PdfOpenResult {
  PdfOpenResult({
    required this.docId,
    required this.pageWidths,
    required this.pageHeights,
    required this.pageRotations,
  });

  int docId;
  List<double> pageWidths;
  List<double> pageHeights;
  List<int> pageRotations;
}

/// One tile. [left]/[top]/[width]/[height] are part points (top-left origin,
/// after rotation); [scale] is device pixels per point.
class PdfTileRequest {
  PdfTileRequest({
    required this.docId,
    required this.page,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.scale,
    required this.requestId,
  });

  int docId;
  int page;
  double left;
  double top;
  double width;
  double height;
  double scale;

  /// Chosen by the caller so it can `cancel` the request while it is queued.
  int requestId;
}

/// Premultiplied pixels, [rowBytes] per row, in the order the backend's
/// [PdfBackendInfo.pixelFormat] reports.
class PdfTileResult {
  PdfTileResult({
    required this.pixels,
    required this.width,
    required this.height,
    required this.rowBytes,
  });

  Uint8List pixels;
  int width;
  int height;
  int rowBytes;
}

@HostApi()
abstract class PdfHostApi {
  PdfBackendInfo info();

  @async
  PdfOpenResult openDocument(PdfOpenRequest request);

  @async
  PdfTileResult renderTile(PdfTileRequest request);

  /// Cancels a queued tile. A tile already rendering finishes, but its reply
  /// is the `cancelled` error. Unknown ids are ignored.
  @async
  void cancel(int requestId);

  @async
  void closeDocument(int docId);

  /// Drops pooled bitmaps and cached renderer state.
  @async
  void trimMemory();
}
