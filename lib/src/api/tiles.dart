import 'dart:typed_data';
import 'dart:ui' as ui;

/// How urgently a tile is wanted. Engines that can prioritise use it; the
/// rest ignore it.
enum TilePriority { visible, nearby, prefetch, thumbnail }

/// A request for one rectangle of one part.
final class TileRequest {
  const TileRequest({
    required this.partIndex,
    required this.region,
    required this.scale,
    this.partRevision = 0,
    this.priority = TilePriority.visible,
    this.background = false,
  });

  final int partIndex;

  /// The region to render, in part points.
  final ui.Rect region;

  /// Pixels per point. Multiply by device pixel ratio for sharp output.
  final double scale;

  /// The [PartInfo.revision] the caller knows about.
  final int partRevision;

  /// Scheduling hint.
  final TilePriority priority;

  /// True for speculative renders (thumbnails, prefetch) that may be dropped
  /// or deprioritised freely.
  final bool background;

  /// Identity of the pixels this request produces: [priority] and
  /// [background] only affect scheduling, so they are not part of it.
  @override
  bool operator ==(Object other) =>
      other is TileRequest &&
      other.partIndex == partIndex &&
      other.region == region &&
      other.scale == scale &&
      other.partRevision == partRevision;

  @override
  int get hashCode => Object.hash(partIndex, region, scale, partRevision);

  @override
  String toString() =>
      'TileRequest(part $partIndex, $region @ ${scale}x, rev $partRevision)';
}

/// One rendered tile. **Ownership transfers to the caller**, who must call
/// [dispose] once it has consumed the tile.
sealed class RenderedTile {
  const RenderedTile();

  /// Width in device pixels.
  int get width;

  /// Height in device pixels.
  int get height;

  /// Approximate memory held by the tile, for cache budgets.
  int get byteSize;

  /// Releases the tile's resources. Idempotent.
  void dispose();
}

/// A tile that is already a GPU/engine image (`ui.Image`): produced by the
/// Office engine and by web PDF rendering.
final class ImageTile extends RenderedTile {
  ImageTile(this.image) : width = image.width, height = image.height;

  final ui.Image image;

  @override
  final int width;

  @override
  final int height;

  bool _disposed = false;

  @override
  int get byteSize => width * height * 4;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

/// Byte order of a [PixelTile]. Both are premultiplied alpha, 8 bits/channel.
enum TilePixelFormat {
  rgba8888(ui.PixelFormat.rgba8888),
  bgra8888(ui.PixelFormat.bgra8888);

  const TilePixelFormat(this.pixelFormat);
  final ui.PixelFormat pixelFormat;
}

/// A tile as raw pixels: produced by native PDF backends.
final class PixelTile extends RenderedTile {
  PixelTile({
    required this.pixels,
    required this.width,
    required this.height,
    this.format = TilePixelFormat.rgba8888,
    int? rowBytes,
  }) : rowBytes = rowBytes ?? width * 4;

  /// Premultiplied pixels, [rowBytes] per row.
  final Uint8List pixels;

  final TilePixelFormat format;

  @override
  final int width;

  @override
  final int height;

  /// Bytes per row; at least `width * 4`.
  final int rowBytes;

  bool _disposed = false;

  @override
  int get byteSize => pixels.lengthInBytes;

  /// Uploads the pixels as a `ui.Image` through `ImageDescriptor.raw`, with no
  /// per-pixel work in Dart. The caller owns (and must dispose) the image.
  Future<ui.Image> toImage() async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        rowBytes: rowBytes,
        pixelFormat: format.pixelFormat,
      );
      codec = await descriptor.instantiateCodec();
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  /// Raw pixels are garbage collected; this only marks the tile consumed.
  @override
  void dispose() => _disposed = true;

  bool get isDisposed => _disposed;
}
