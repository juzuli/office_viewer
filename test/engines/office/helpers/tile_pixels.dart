import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:office_viewer/office_viewer.dart' show ImageTile, RenderedTile;

/// The premultiplied RGBA pixels of an [ImageTile] (tests only).
Future<Uint8List> pixelsOf(RenderedTile tile) async {
  final data = await (tile as ImageTile).image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// RGB of the pixel at ([x], [y]).
Future<(int, int, int)> pixelAt(RenderedTile tile, int x, int y) async {
  final px = await pixelsOf(tile);
  final i = (y * tile.width + x) * 4;
  return (px[i], px[i + 1], px[i + 2]);
}

/// How many pixels are not pure white.
Future<int> nonWhitePixels(RenderedTile tile) async {
  final px = await pixelsOf(tile);
  var n = 0;
  for (var i = 0; i + 3 < px.length; i += 4) {
    if (px[i] != 255 || px[i + 1] != 255 || px[i + 2] != 255) n++;
  }
  return n;
}
