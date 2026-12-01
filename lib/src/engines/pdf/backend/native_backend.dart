import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../../../api/tiles.dart';
import 'pdf_api.g.dart';
import 'pdf_backend.dart';

/// The OS render backend (Android `PdfRenderer`, Apple CoreGraphics) behind
/// the Pigeon channel generated from `pigeons/pdf_api.dart`.
///
/// Pixels cross the channel as one `Uint8List` per tile and become a
/// [PixelTile], which uploads them without any per-pixel work in Dart.
final class NativePdfBackend implements PdfRenderBackend {
  /// [api] is injectable for tests; the default talks to the registered
  /// plugin.
  NativePdfBackend({PdfHostApi? api}) : _api = api ?? PdfHostApi();

  final PdfHostApi _api;

  Future<PdfBackendCapabilities>? _capabilities;

  /// Known after the first [capabilities] call, so [renderTile] can send its
  /// request without an extra async hop (a `cancel` issued right after must
  /// not overtake the request it targets).
  TilePixelFormat? _format;

  @override
  Future<PdfBackendCapabilities> capabilities() {
    final cached = _capabilities;
    if (cached != null) return cached;
    final fresh = _guard(() async {
      final info = await _api.info();
      _format = info.pixelFormat == 1
          ? TilePixelFormat.bgra8888
          : TilePixelFormat.rgba8888;
      return PdfBackendCapabilities(
        supportsNativePassword: info.supportsNativePassword,
        maxConcurrentRenders: info.maxConcurrentRenders.clamp(1, 8),
        pixelFormat: info.pixelFormat == 1
            ? TilePixelFormat.bgra8888
            : TilePixelFormat.rgba8888,
        platform: info.platform,
      );
    });
    _capabilities = fresh;
    // A failure (plugin not registered yet) must not be cached.
    fresh.then<void>((_) {}, onError: (Object _) => _capabilities = null);
    return fresh;
  }

  @override
  Future<PdfOpenedDocument> openDocument({
    Uint8List? bytes,
    String? path,
    String? password,
    int? maxBytes,
  }) {
    assert(
      (bytes == null) != (path == null),
      'Pass exactly one of bytes and path.',
    );
    return _guard(() async {
      final result = await _api.openDocument(
        PdfOpenRequest(
          bytes: bytes,
          path: path,
          password: password,
          maxBytes: maxBytes,
        ),
      );
      final n = result.pageWidths.length;
      return PdfOpenedDocument(
        docId: result.docId,
        pageSizes: [
          for (var i = 0; i < n; i++)
            ui.Size(result.pageWidths[i], result.pageHeights[i]),
        ],
        pageRotations: result.pageRotations,
      );
    });
  }

  @override
  Future<PixelTile> renderTile({
    required int docId,
    required int page,
    required ui.Rect region,
    required double scale,
    required int requestId,
  }) {
    return _guard(() async {
      final format = _format ?? (await capabilities()).pixelFormat;
      final tile = await _api.renderTile(
        PdfTileRequest(
          docId: docId,
          page: page,
          left: region.left,
          top: region.top,
          width: region.width,
          height: region.height,
          scale: scale,
          requestId: requestId,
        ),
      );
      return PixelTile(
        pixels: tile.pixels,
        width: tile.width,
        height: tile.height,
        format: format,
        rowBytes: tile.rowBytes,
      );
    });
  }

  @override
  Future<void> cancel(int requestId) => _guard(() => _api.cancel(requestId));

  @override
  Future<void> closeDocument(int docId) =>
      _guard(() => _api.closeDocument(docId));

  @override
  Future<void> trimMemory() => _guard(_api.trimMemory);

  /// Maps channel failures to [PdfBackendException]s.
  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      throw PdfBackendException(_codeOf(e.code), e.message ?? e.code);
    } on MissingPluginException catch (e) {
      throw PdfBackendException(
        PdfBackendErrorCode.unavailable,
        e.message ?? 'The office_viewer native PDF backend is not available.',
      );
    }
  }

  static PdfBackendErrorCode _codeOf(String code) => switch (code) {
    'password_required' => PdfBackendErrorCode.passwordRequired,
    'incorrect_password' => PdfBackendErrorCode.incorrectPassword,
    'corrupt' => PdfBackendErrorCode.corrupt,
    'not_found' => PdfBackendErrorCode.notFound,
    'limit' => PdfBackendErrorCode.limit,
    'unsupported' => PdfBackendErrorCode.unsupported,
    'out_of_memory' => PdfBackendErrorCode.outOfMemory,
    'cancelled' => PdfBackendErrorCode.cancelled,
    'closed' => PdfBackendErrorCode.closed,
    'bad_argument' => PdfBackendErrorCode.badArgument,
    _ => PdfBackendErrorCode.unknown,
  };
}
