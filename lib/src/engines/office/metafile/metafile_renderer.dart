import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../../support/isolate_runner.dart';
import '../fonts/font_registry.dart';
import '../paint/ui_scheduler.dart';
import 'dib.dart';
import 'metafile.dart';
import 'metafile_player.dart';

/// The largest side of a rendered metafile.
const int maxMetafileRenderSide = 4096;

/// Largest embedded bitmap (bytes) decoded on the UI isolate; bigger ones go
/// to a worker.
const int _inlineDibBytes = 512 * 1024;

/// Records played between checks of the frame budget.
const int _slice = 2000;

/// Renders [mf] to an image [width] pixels wide (height from the picture's
/// aspect unless given). Embedded bitmaps are decoded first (no larger than
/// the output), the fonts the records name are loaded, and playback yields
/// to the event loop so a large picture never stalls a frame. Returns null
/// when the picture cannot be drawn; never throws.
Future<ui.Image?> renderMetafile(
  Metafile mf, {
  required int width,
  int? height,
  FontRegistry? fonts,
}) async {
  final registry = fonts ?? FontRegistry.instance;
  final w = width.clamp(1, maxMetafileRenderSide);
  final h = (height ?? (w * mf.aspect).round()).clamp(1, maxMetafileRenderSide);
  final decoded = <MfImageKey, ui.Image>{};
  try {
    try {
      await registry.ensureFamilies(mf.faces.isEmpty ? [null] : mf.faces);
    } catch (_) {
      // Text falls back to whatever family is registered.
    }
    final maxDim = math.max(w, h);
    for (final key in metafileImageNeeds(mf)) {
      final img = await _decode(key, maxDim);
      if (img != null) decoded[key] = img;
    }
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    );
    final player = MetafilePlayer(
      mf,
      width: w,
      height: h,
      images: decoded,
      fonts: registry,
    );
    final watch = Stopwatch()..start();
    while (!player.playSome(canvas, _slice)) {
      await UiScheduler.yieldIfNeeded(watch);
    }
    player.finish(canvas);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  } catch (_) {
    return null;
  } finally {
    for (final img in decoded.values) {
      img.dispose();
    }
  }
}

Future<ui.Image?> _decode(MfImageKey key, int maxDim) async {
  final (dib, variant, colorKey) = key;
  try {
    final embedded = dibEmbeddedImage(dib);
    if (embedded != null) {
      final info = parseDibInfo(dib.info);
      final wide = info == null || info.width >= info.height;
      final side = info == null ? maxDim : (wide ? info.width : info.height);
      final target = side > maxDim ? maxDim : null;
      final codec = await ui.instantiateImageCodec(
        embedded,
        targetWidth: wide ? target : null,
        targetHeight: wide ? null : target,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    }
    final DibPixels? px;
    if (dib.byteSize > _inlineDibBytes) {
      px = await runOffUiIsolate(
        () => decodeDib(dib, maxDim: maxDim, variant: variant, key: colorKey),
      );
    } else {
      px = decodeDib(dib, maxDim: maxDim, variant: variant, key: colorKey);
    }
    if (px == null) return null;
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      px.rgba,
      px.width,
      px.height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return await done.future;
  } catch (_) {
    return null;
  }
}
