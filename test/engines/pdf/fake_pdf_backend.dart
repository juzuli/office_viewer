import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:office_viewer/src/api/tiles.dart';
import 'package:office_viewer/src/engines/pdf/backend/pdf_backend.dart';

/// A scriptable [PdfRenderBackend] for host tests: no platform channel.
///
/// Renders are completed by the test ([pendingRenders]) or immediately
/// ([autoComplete]); every call is recorded.
class FakePdfBackend implements PdfRenderBackend {
  FakePdfBackend({
    this.supportsNativePassword = true,
    this.maxConcurrentRenders = 2,
    this.pageSizes = const [ui.Size(612, 792)],
    this.userPassword,
    this.autoComplete = true,
    this.openError,
  });

  bool supportsNativePassword;
  int maxConcurrentRenders;
  List<ui.Size> pageSizes;

  /// When set, documents need this password.
  String? userPassword;

  /// Complete renders at once. When false they wait in [pendingRenders].
  bool autoComplete;

  /// Thrown by every open when set.
  PdfBackendException? openError;

  /// Decides per open (after [openError]): return the exception to throw, or
  /// null to let the open go on. Lets a test model "the OS rejects the
  /// original bytes but takes a rewrite".
  PdfBackendException? Function(
    Uint8List? bytes,
    String? path,
    String? password,
  )?
  openFilter;

  int _nextDocId = 1;
  final Set<int> openDocs = {};
  final List<RecordedRender> renders = [];
  final List<RecordedRender> pendingRenders = [];
  final List<int> cancelled = [];
  final List<int> closedDocs = [];
  final List<({String? password, int? bytes, String? path})> opens = [];
  int trimCount = 0;

  /// Errors to throw from the next render calls, in order (consumed one per
  /// render).
  final List<PdfBackendException> renderErrors = [];

  int get maxInFlight => _maxInFlight;
  int _inFlight = 0;
  int _maxInFlight = 0;

  @override
  Future<PdfBackendCapabilities> capabilities() async => PdfBackendCapabilities(
    supportsNativePassword: supportsNativePassword,
    maxConcurrentRenders: maxConcurrentRenders,
    pixelFormat: TilePixelFormat.rgba8888,
    platform: 'fake',
  );

  @override
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  }) async {
    opens.add((password: password, bytes: bytes?.length, path: path));
    final err = openError;
    if (err != null) throw err;
    final filtered = openFilter?.call(bytes, path, password);
    if (filtered != null) throw filtered;
    final pw = userPassword;
    if (pw != null && bytes?.first != 0x25 /* decrypted fake: '%' */ ) {
      if (!supportsNativePassword || password == null) {
        throw const PdfBackendException(
          PdfBackendErrorCode.passwordRequired,
          'needs a password',
        );
      }
      if (password != pw) {
        throw const PdfBackendException(
          PdfBackendErrorCode.incorrectPassword,
          'wrong password',
        );
      }
    }
    final id = _nextDocId++;
    openDocs.add(id);
    return PdfOpenedDocument(
      docId: id,
      pageSizes: pageSizes,
      pageRotations: List.filled(pageSizes.length, 0),
    );
  }

  @override
  Future<PixelTile> renderTile({
    required int docId,
    required int page,
    required ui.Rect region,
    required double scale,
    required int requestId,
  }) async {
    final r = RecordedRender(docId, page, region, scale, requestId);
    renders.add(r);
    _inFlight++;
    if (_inFlight > _maxInFlight) _maxInFlight = _inFlight;
    try {
      if (renderErrors.isNotEmpty) throw renderErrors.removeAt(0);
      if (!openDocs.contains(docId)) {
        throw const PdfBackendException(PdfBackendErrorCode.closed, 'closed');
      }
      if (!autoComplete) {
        pendingRenders.add(r);
        await r.completer.future;
      }
      return _tile(region, scale);
    } finally {
      _inFlight--;
      pendingRenders.remove(r);
    }
  }

  PixelTile _tile(ui.Rect region, double scale) {
    final w = (region.width * scale).ceil();
    final h = (region.height * scale).ceil();
    return PixelTile(pixels: Uint8List(w * h * 4), width: w, height: h);
  }

  @override
  Future<void> cancel(int requestId) async {
    cancelled.add(requestId);
    for (final r in List.of(pendingRenders)) {
      if (r.requestId == requestId) {
        r.completer.completeError(
          const PdfBackendException(PdfBackendErrorCode.cancelled, 'cancelled'),
        );
      }
    }
  }

  @override
  Future<void> closeDocument(int docId) async {
    closedDocs.add(docId);
    openDocs.remove(docId);
    for (final r in List.of(pendingRenders)) {
      if (r.docId == docId) {
        r.completer.completeError(
          const PdfBackendException(PdfBackendErrorCode.closed, 'closed'),
        );
      }
    }
  }

  @override
  Future<void> trimMemory() async => trimCount++;

  /// Lets the oldest pending render finish.
  void completeNext() {
    pendingRenders.first.completer.complete();
  }
}

class RecordedRender {
  RecordedRender(
    this.docId,
    this.page,
    this.region,
    this.scale,
    this.requestId,
  );

  final int docId;
  final int page;
  final ui.Rect region;
  final double scale;
  final int requestId;
  final Completer<void> completer = Completer<void>();
}
