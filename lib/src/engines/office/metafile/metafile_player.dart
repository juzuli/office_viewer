import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../fonts/font_registry.dart';
import '../legacy/legacy_common.dart' show decodeCp1252;
import 'dib.dart';
import 'metafile.dart';

// Replays a [Metafile] onto a canvas with a GDI device-context state
// machine: window / viewport / world transforms, the object table, SaveDC
// stack, clipping, the path bracket and the current position.
//
// Everything is drawn in **output pixels**: each primitive is built in
// logical units and transformed with logical -> page -> device -> output, so
// ellipses and arcs stay right under rotated or non-uniform transforms,
// hatches and hairlines are crisp, and text is laid out upright.

/// A decoded bitmap the player needs: the DIB, how it is decoded and the
/// colour key of [DibVariant.colorKey].
typedef MfImageKey = (MfDib, DibVariant, int);

/// The bitmaps [mf] draws, so the renderer can decode them before playback.
Set<MfImageKey> metafileImageNeeds(Metafile mf) {
  final out = <MfImageKey>{};
  final r = mf.records;
  for (var i = 0; i < r.length; i++) {
    final rec = r[i];
    if (rec is MfCreateObject) {
      final o = rec.object;
      if (o is MfBrush && o.pattern != null) {
        out.add((
          o.pattern!,
          o.mono ? DibVariant.monoMask : DibVariant.normal,
          0,
        ));
      }
    } else if (rec is MfBlit && rec.dib != null) {
      if (_isMaskPair(r, i)) {
        out.add((rec.dib!, DibVariant.inverseLumaMask, 0));
        out.add(((r[i + 1] as MfBlit).dib!, DibVariant.normal, 0));
        i++;
        continue;
      }
      out.add(_blitKey(rec));
      if (rec.kind == MfBlitKind.mask && rec.mask != null) {
        out.add((rec.mask!, DibVariant.lumaMask, 0));
      }
    }
  }
  return out;
}

MfImageKey _blitKey(MfBlit b) => switch (b.kind) {
  MfBlitKind.alphaBlend when (b.extra >> 8) & Gdi.acSrcAlpha != 0 => (
    b.dib!,
    DibVariant.alpha,
    0,
  ),
  MfBlitKind.transparent => (b.dib!, DibVariant.colorKey, b.extra),
  _ => (b.dib!, DibVariant.normal, 0),
};

/// The classic transparency idiom: a SRCAND blit of a mask followed by a
/// SRCPAINT / SRCINVERT blit of the picture to the same rectangle.
bool _isMaskPair(List<MfRecord> r, int i) {
  if (i + 1 >= r.length) return false;
  final a = r[i], b = r[i + 1];
  if (a is! MfBlit || b is! MfBlit || a.dib == null || b.dib == null) {
    return false;
  }
  final second = Gdi.rop3(b.rop);
  return Gdi.rop3(a.rop) == Gdi.ropSrcAnd &&
      (second == Gdi.ropSrcPaint || second == Gdi.ropSrcInvert) &&
      a.dstX == b.dstX &&
      a.dstY == b.dstY &&
      a.dstW == b.dstW &&
      a.dstH == b.dstH;
}

/// A 2D affine map `x' = a x + c y + e`, `y' = b x + d y + f`.
class _Affine {
  const _Affine(this.a, this.b, this.c, this.d, this.e, this.f);

  static const _Affine identity = _Affine(1, 0, 0, 1, 0, 0);

  final double a, b, c, d, e, f;

  /// This map after [o]: `p -> this(o(p))`.
  _Affine times(_Affine o) => _Affine(
    a * o.a + c * o.b,
    b * o.a + d * o.b,
    a * o.c + c * o.d,
    b * o.c + d * o.d,
    a * o.e + c * o.f + e,
    b * o.e + d * o.f + f,
  );

  double x(double px, double py) => a * px + c * py + e;
  double y(double px, double py) => b * px + d * py + f;
  ui.Offset apply(double px, double py) => ui.Offset(x(px, py), y(px, py));

  double get det => a * d - b * c;

  /// The average linear scale.
  double get scale => math.sqrt(det.abs());

  bool get axisAligned => b.abs() < 1e-12 && c.abs() < 1e-12;

  bool get isFinite =>
      a.isFinite &&
      b.isFinite &&
      c.isFinite &&
      d.isFinite &&
      e.isFinite &&
      f.isFinite;

  _Affine? get inverse {
    final dt = det;
    if (dt.abs() < 1e-18) return null;
    final ia = d / dt, ib = -b / dt, ic = -c / dt, id = a / dt;
    return _Affine(ia, ib, ic, id, -(ia * e + ic * f), -(ib * e + id * f));
  }

  Float64List get matrix4 => Float64List.fromList([
    a, b, 0, 0, //
    c, d, 0, 0,
    0, 0, 1, 0,
    e, f, 0, 1,
  ]);
}

/// The device context.
class _Dc {
  _Dc({
    required this.mapMode,
    required this.wox,
    required this.woy,
    required this.wex,
    required this.wey,
    required this.vox,
    required this.voy,
    required this.vex,
    required this.vey,
  });

  int mapMode;
  double wox, woy, wex, wey;
  double vox, voy, vex, vey;
  _Affine world = _Affine.identity;
  MfPen pen = _blackPen;
  MfBrush brush = _whiteBrush;
  MfFont font = _systemFont;
  int bkMode = Gdi.opaque;
  int bkColor = 0xFFFFFF;
  int textColor = 0;
  int textAlign = 0;
  int polyFill = Gdi.alternate;
  int rop2 = Gdi.r2CopyPen;
  int stretch = 1;
  int arcDirection = Gdi.adCounterClockwise;
  double miter = 10;
  int brushOrgX = 0, brushOrgY = 0;

  /// The clip in output pixels; null is no clip.
  ui.Path? clip;
  double cpx = 0, cpy = 0;

  _Dc copy() =>
      _Dc(
          mapMode: mapMode,
          wox: wox,
          woy: woy,
          wex: wex,
          wey: wey,
          vox: vox,
          voy: voy,
          vex: vex,
          vey: vey,
        )
        ..world = world
        ..pen = pen
        ..brush = brush
        ..font = font
        ..bkMode = bkMode
        ..bkColor = bkColor
        ..textColor = textColor
        ..textAlign = textAlign
        ..polyFill = polyFill
        ..rop2 = rop2
        ..stretch = stretch
        ..arcDirection = arcDirection
        ..miter = miter
        ..brushOrgX = brushOrgX
        ..brushOrgY = brushOrgY
        ..clip = clip
        ..cpx = cpx
        ..cpy = cpy;
}

const MfPen _blackPen = MfPen(style: Gdi.psSolid, width: 0, color: 0);
const MfBrush _whiteBrush = MfBrush(style: Gdi.bsSolid, color: 0xFFFFFF);
const MfFont _systemFont = MfFont(height: 0, weight: 700);

MfObject? _stockObject(int n) => switch (n) {
  Gdi.whiteBrush => _whiteBrush,
  Gdi.ltGrayBrush => const MfBrush(style: Gdi.bsSolid, color: 0xC0C0C0),
  Gdi.grayBrush => const MfBrush(style: Gdi.bsSolid, color: 0x808080),
  Gdi.dkGrayBrush => const MfBrush(style: Gdi.bsSolid, color: 0x404040),
  Gdi.blackBrush => const MfBrush(style: Gdi.bsSolid, color: 0),
  Gdi.nullBrush => const MfBrush(style: Gdi.bsNull),
  Gdi.whitePen => const MfPen(style: Gdi.psSolid, width: 0, color: 0xFFFFFF),
  Gdi.blackPen => _blackPen,
  Gdi.nullPen => const MfPen(style: Gdi.psNull, width: 0, color: 0),
  10 || 11 || 16 => const MfFont(height: 0, face: 'Courier New'),
  12 || 14 => const MfFont(height: 0, face: 'Arial'),
  Gdi.systemFont => _systemFont,
  17 => const MfFont(height: -11, face: 'Arial'),
  Gdi.dcBrush => _whiteBrush,
  Gdi.dcPen => _blackPen,
  _ => null,
};

/// Plays a [Metafile] onto a canvas of [width] x [height] output pixels.
///
/// Call [playSome] until it returns true (or [playAll]), then [finish].
/// [images] holds the bitmaps [metafileImageNeeds] listed, decoded; a
/// missing one is skipped.
class MetafilePlayer {
  MetafilePlayer(
    this.mf, {
    required this.width,
    required this.height,
    this.images = const {},
    FontRegistry? fonts,
  }) : fonts = fonts ?? FontRegistry.instance {
    final w = width.toDouble(), h = height.toDouble();
    final ex = mf.extentX == 0 ? 1.0 : mf.extentX;
    final ey = mf.extentY == 0 ? 1.0 : mf.extentY;
    _out = _Affine(
      w / ex,
      0,
      0,
      h / ey,
      -mf.originX * w / ex,
      -mf.originY * h / ey,
    );
    if (mf.format == MetafileFormat.emf) {
      _devicePx = _out.a.abs();
      _dc = _Dc(
        mapMode: Gdi.mmText,
        wox: 0,
        woy: 0,
        wex: 1,
        wey: 1,
        vox: 0,
        voy: 0,
        vex: 1,
        vey: 1,
      );
    } else {
      final upi = mf.unitsPerInch;
      _devicePx = upi != null && upi > 0 ? upi / 96 * _out.a.abs() : 1.0;
      _dc = _Dc(
        mapMode: Gdi.mmAnisotropic,
        wox: mf.originX,
        woy: mf.originY,
        wex: ex,
        wey: ey,
        vox: mf.originX,
        voy: mf.originY,
        vex: ex,
        vey: ey,
      );
    }
    _devicePx = _devicePx.clamp(0.05, 64.0);
  }

  final Metafile mf;
  final int width;
  final int height;
  final Map<MfImageKey, ui.Image> images;
  final FontRegistry fonts;

  late final _Affine _out;

  /// Output pixels per reference-device pixel (cosmetic pens, patterns).
  late double _devicePx;
  late _Dc _dc;
  final List<_Dc> _saved = [];
  final Map<int, MfObject> _objects = {};
  _Affine? _mCache;

  ui.Canvas? _canvas;
  ui.Path? _canvasClip;
  bool _clipSaved = false;

  // Path bracket: [_bracket] while recording, [_path] once ended.
  ui.Path? _bracket;
  bool _bracketOpen = false;
  ui.Path? _path;
  bool _pathWidened = false;

  int _next = 0;

  /// Records played so far.
  int get position => _next;

  bool get done => _next >= mf.records.length;

  /// Plays every record.
  void playAll(ui.Canvas canvas) {
    while (!playSome(canvas, 1 << 30)) {}
    finish(canvas);
  }

  /// Plays up to [count] records; true when all are played.
  bool playSome(ui.Canvas canvas, int count) {
    _canvas = canvas;
    final records = mf.records;
    var n = 0;
    while (_next < records.length && n < count) {
      final i = _next;
      var used = 1;
      try {
        used = _exec(records, i);
      } catch (_) {
        // A record that cannot be drawn is skipped.
      }
      _next = i + used;
      n += used;
    }
    return done;
  }

  /// Closes the clip layer the player keeps on [canvas].
  void finish(ui.Canvas canvas) {
    if (_clipSaved) {
      canvas.restore();
      _clipSaved = false;
    }
    _canvasClip = null;
  }

  ui.Canvas get _c => _canvas!;

  // --- transforms ----------------------------------------------------------

  _Affine get _m => _mCache ??= _out.times(_page()).times(_dc.world);

  void _dirty() => _mCache = null;

  _Affine _page() {
    final dc = _dc;
    var mode = dc.mapMode;
    if (mf.format == MetafileFormat.wmf && mode != Gdi.mmIsotropic) {
      mode = Gdi.mmAnisotropic;
    }
    double sx, sy;
    switch (mode) {
      case Gdi.mmLoMetric:
      case Gdi.mmHiMetric:
      case Gdi.mmLoEnglish:
      case Gdi.mmHiEnglish:
      case Gdi.mmTwips:
        final mm = switch (mode) {
          Gdi.mmLoMetric => 0.1,
          Gdi.mmHiMetric => 0.01,
          Gdi.mmLoEnglish => 0.254,
          Gdi.mmHiEnglish => 0.0254,
          _ => 25.4 / 1440,
        };
        sx = mm * mf.pxPerMmX;
        sy = -mm * mf.pxPerMmY;
      case Gdi.mmIsotropic:
      case Gdi.mmAnisotropic:
        sx = dc.vex / (dc.wex == 0 ? 1 : dc.wex);
        sy = dc.vey / (dc.wey == 0 ? 1 : dc.wey);
        if (mode == Gdi.mmIsotropic) {
          final m = math.min(sx.abs(), sy.abs());
          sx = sx < 0 ? -m : m;
          sy = sy < 0 ? -m : m;
        }
      default:
        sx = 1;
        sy = 1;
    }
    return _Affine(sx, 0, 0, sy, dc.vox - dc.wox * sx, dc.voy - dc.woy * sy);
  }

  ui.Offset _pt(num x, num y) => _m.apply(x.toDouble(), y.toDouble());

  // --- colours -------------------------------------------------------------

  static ui.Color _color(int bgr, [int alpha = 255]) => ui.Color.fromARGB(
    alpha,
    bgr & 0xFF,
    (bgr >> 8) & 0xFF,
    (bgr >> 16) & 0xFF,
  );

  int _rop2Color(int bgr) => switch (_dc.rop2) {
    Gdi.r2Black => 0,
    Gdi.r2White => 0xFFFFFF,
    Gdi.r2NotCopyPen => (~bgr) & 0xFFFFFF,
    _ => bgr,
  };

  // --- clipping ------------------------------------------------------------

  void _clipSync() {
    final want = _dc.clip;
    if (identical(want, _canvasClip)) return;
    if (_clipSaved) {
      _c.restore();
      _clipSaved = false;
    }
    if (want != null) {
      _c.save();
      _c.clipPath(want);
      _clipSaved = true;
    }
    _canvasClip = want;
  }

  ui.Path _everything() => ui.Path()
    ..addRect(
      ui.Rect.fromLTWH(-2, -2, width.toDouble() + 4, height.toDouble() + 4),
    );

  void _combineClip(ui.Path region, int mode) {
    final cur = _dc.clip;
    switch (mode) {
      case Gdi.rgnAnd:
        _dc.clip = cur == null
            ? region
            : ui.Path.combine(ui.PathOperation.intersect, cur, region);
      case Gdi.rgnOr:
        _dc.clip = cur == null
            ? null
            : ui.Path.combine(ui.PathOperation.union, cur, region);
      case Gdi.rgnXor:
        _dc.clip = ui.Path.combine(
          ui.PathOperation.xor,
          cur ?? _everything(),
          region,
        );
      case Gdi.rgnDiff:
        _dc.clip = ui.Path.combine(
          ui.PathOperation.difference,
          cur ?? _everything(),
          region,
        );
      default: // RGN_COPY
        _dc.clip = region;
    }
  }

  /// A logical rectangle as an output path.
  ui.Path _rectPath(num l, num t, num r, num b) {
    final m = _m;
    if (m.axisAligned) {
      return ui.Path()..addRect(ui.Rect.fromPoints(_pt(l, t), _pt(r, b)));
    }
    return ui.Path()
      ..addPolygon([_pt(l, t), _pt(r, t), _pt(r, b), _pt(l, b)], true);
  }

  ui.Path _rectsPath(Int32List rects, {required bool logical}) {
    final p = ui.Path();
    for (var i = 0; i + 3 < rects.length; i += 4) {
      if (logical) {
        p.addPath(
          _rectPath(rects[i], rects[i + 1], rects[i + 2], rects[i + 3]),
          ui.Offset.zero,
        );
      } else {
        p.addRect(
          ui.Rect.fromPoints(
            _out.apply(rects[i].toDouble(), rects[i + 1].toDouble()),
            _out.apply(rects[i + 2].toDouble(), rects[i + 3].toDouble()),
          ),
        );
      }
    }
    return p;
  }

  // --- painting ------------------------------------------------------------

  ui.PathFillType get _fillType => _dc.polyFill == Gdi.winding
      ? ui.PathFillType.nonZero
      : ui.PathFillType.evenOdd;

  /// Adds [p] (output pixels) to the path bracket, or fills and strokes it.
  void _figure(ui.Path p, {bool fill = true, bool stroke = true}) {
    final bracket = _bracket;
    if (bracket != null) {
      bracket.addPath(p, ui.Offset.zero);
      _bracketOpen = false;
      return;
    }
    _clipSync();
    if (fill) _fill(p);
    if (stroke) _stroke(p);
  }

  void _fill(ui.Path path, [MfBrush? brush]) {
    final br = brush ?? _dc.brush;
    if (br.isNull || _dc.rop2 == Gdi.r2Nop) return;
    if (br.style == Gdi.bsHatched) {
      _hatch(path, br);
      return;
    }
    final pattern = br.pattern;
    if (pattern != null) {
      final img =
          images[(
            pattern,
            br.mono ? DibVariant.monoMask : DibVariant.normal,
            0,
          )];
      if (img != null) {
        _patternFill(path, br, img);
        return;
      }
      // The bitmap could not be decoded: a neutral grey.
      _c.drawPath(path, ui.Paint()..color = const ui.Color(0xFF808080));
      return;
    }
    _c.drawPath(path, ui.Paint()..color = _color(_rop2Color(br.color)));
  }

  void _patternFill(ui.Path path, MfBrush br, ui.Image img) {
    final s = _devicePx;
    final org = _out.apply(_dc.brushOrgX.toDouble(), _dc.brushOrgY.toDouble());
    final shader = ui.ImageShader(
      img,
      ui.TileMode.repeated,
      ui.TileMode.repeated,
      _Affine(s, 0, 0, s, org.dx, org.dy).matrix4,
      filterQuality: ui.FilterQuality.none,
    );
    if (br.mono) {
      // 1 bits take the background colour, 0 bits the text colour.
      _c.drawPath(path, ui.Paint()..color = _color(_dc.bkColor));
      _c.drawPath(
        path,
        ui.Paint()
          ..shader = shader
          ..colorFilter = ui.ColorFilter.mode(
            _color(_dc.textColor),
            ui.BlendMode.srcIn,
          ),
      );
      return;
    }
    _c.drawPath(path, ui.Paint()..shader = shader);
  }

  void _hatch(ui.Path path, MfBrush br) {
    final bounds = path.getBounds();
    if (bounds.isEmpty || !bounds.isFinite) return;
    _c.save();
    _c.clipPath(path);
    if (_dc.bkMode == Gdi.opaque) {
      _c.drawPath(path, ui.Paint()..color = _color(_dc.bkColor));
    }
    const step = 8.0;
    final b = bounds.inflate(step);
    if ((b.width + b.height) / step > 40000) {
      _c.restore();
      return;
    }
    final lines = ui.Path();
    final hatch = br.hatch;
    final left = (b.left / step).floorToDouble() * step;
    final top = (b.top / step).floorToDouble() * step;
    if (hatch == Gdi.hsHorizontal || hatch == Gdi.hsCross) {
      for (var y = top; y <= b.bottom; y += step) {
        lines
          ..moveTo(b.left, y + 0.5)
          ..lineTo(b.right, y + 0.5);
      }
    }
    if (hatch == Gdi.hsVertical || hatch == Gdi.hsCross) {
      for (var x = left; x <= b.right; x += step) {
        lines
          ..moveTo(x + 0.5, b.top)
          ..lineTo(x + 0.5, b.bottom);
      }
    }
    final h = b.height;
    if (hatch == Gdi.hsFDiagonal || hatch == Gdi.hsDiagCross) {
      // "\": down to the right.
      for (var x = left - h; x <= b.right; x += step) {
        lines
          ..moveTo(x, b.top)
          ..lineTo(x + h, b.top + h);
      }
    }
    if (hatch == Gdi.hsBDiagonal || hatch == Gdi.hsDiagCross) {
      // "/": up to the right.
      for (var x = left - h; x <= b.right; x += step) {
        lines
          ..moveTo(x, b.top + h)
          ..lineTo(x + h, b.top);
      }
    }
    _c.drawPath(
      lines,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = _color(_rop2Color(br.color)),
    );
    _c.restore();
  }

  /// The output stroke width of the selected pen (0 is a hairline).
  double _penWidth(MfPen pen) {
    if (pen.cosmetic || pen.width <= 0) return 0;
    final w = pen.width * _m.scale;
    return w < 1 || !w.isFinite ? 0 : w;
  }

  void _stroke(ui.Path path, [MfPen? which]) {
    final pen = which ?? _dc.pen;
    if (pen.isNull || _dc.rop2 == Gdi.r2Nop) return;
    final w = _penWidth(pen);
    final paint = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = w
      ..color = _color(_rop2Color(pen.color));
    if (w > 0) {
      paint.strokeCap = switch (pen.style & Gdi.psEndCapMask) {
        Gdi.psEndCapSquare => ui.StrokeCap.square,
        Gdi.psEndCapFlat => ui.StrokeCap.butt,
        _ => ui.StrokeCap.round,
      };
      switch (pen.style & Gdi.psJoinMask) {
        case Gdi.psJoinBevel:
          paint.strokeJoin = ui.StrokeJoin.bevel;
        case Gdi.psJoinMiter:
          paint
            ..strokeJoin = ui.StrokeJoin.miter
            ..strokeMiterLimit = _dc.miter;
        default:
          paint.strokeJoin = ui.StrokeJoin.round;
      }
    }
    final pattern = _dashPattern(pen, w);
    if (pattern == null) {
      _c.drawPath(path, paint);
      return;
    }
    if (_dc.bkMode == Gdi.opaque) {
      // Opaque background: the gaps take the background colour.
      _c.drawPath(
        path,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = ui.StrokeCap.butt
          ..color = _color(_dc.bkColor),
      );
    }
    _c.drawPath(_dashed(path, pattern), paint);
  }

  List<double>? _dashPattern(MfPen pen, double w) {
    final style = pen.lineStyle;
    final wide = w >= 1.5;
    final u = wide ? w : _devicePx;
    switch (style) {
      case Gdi.psDash:
        return wide ? [3 * u, u] : [18 * u, 6 * u];
      case Gdi.psDot:
        return wide ? [u, u] : [3 * u, 3 * u];
      case Gdi.psDashDot:
        return wide ? [3 * u, u, u, u] : [9 * u, 6 * u, 3 * u, 6 * u];
      case Gdi.psDashDotDot:
        return wide
            ? [3 * u, u, u, u, u, u]
            : [9 * u, 3 * u, 3 * u, 3 * u, 3 * u, 3 * u];
      case Gdi.psAlternate:
        return [_devicePx, _devicePx];
      case Gdi.psUserStyle:
        final e = pen.styleEntries;
        if (e == null || e.isEmpty) return null;
        final unit = pen.cosmetic ? _devicePx : _m.scale;
        final out = [for (final v in e) math.max(0.5, v * unit)];
        if (out.length.isOdd) out.addAll(List.of(out));
        return out;
      default:
        return null;
    }
  }

  static ui.Path _dashed(ui.Path src, List<double> pattern) {
    var total = 0.0;
    for (final v in pattern) {
      total += v;
    }
    if (total < 0.25) return src;
    final out = ui.Path();
    var budget = 200000;
    for (final m in src.computeMetrics()) {
      if (m.length / total * pattern.length > budget) return src;
      var d = 0.0;
      var i = 0;
      while (d < m.length) {
        final len = pattern[i % pattern.length];
        if (i.isEven) {
          out.addPath(
            m.extractPath(d, math.min(d + len, m.length)),
            ui.Offset.zero,
          );
        }
        d += len;
        i++;
        budget--;
      }
    }
    return out;
  }

  // --- records -------------------------------------------------------------

  int _exec(List<MfRecord> records, int i) {
    final rec = records[i];
    switch (rec) {
      case MfSetOrgExt():
        _orgExt(rec);
      case MfScaleExt():
        _scaleExt(rec);
      case MfSetValue():
        _setValue(rec);
      case MfSetBrushOrg():
        _dc.brushOrgX = rec.x;
        _dc.brushOrgY = rec.y;
      case MfSaveDc():
        _saved.add(_dc.copy());
      case MfRestoreDc():
        _restore(rec.saved);
      case MfWorldTransform():
        _worldTransform(rec);
      case MfCreateObject():
        _objects[rec.index] = rec.object;
      case MfSelectObject():
        _select(rec.index);
      case MfDeleteObject():
        _objects.remove(rec.index);
      case MfMoveTo():
        _dc.cpx = rec.x.toDouble();
        _dc.cpy = rec.y.toDouble();
        final b = _bracket;
        if (b != null) {
          final p = _pt(rec.x, rec.y);
          b.moveTo(p.dx, p.dy);
          _bracketOpen = true;
        }
      case MfLineTo():
        _lineTo(rec.x.toDouble(), rec.y.toDouble());
      case MfPoly():
        _poly(rec);
      case MfPolyPoly():
        _polyPoly(rec);
      case MfPolyDraw():
        _polyDraw(rec);
      case MfShape():
        _shape(rec);
      case MfArc():
        _arc(rec);
      case MfAngleArc():
        _angleArc(rec);
      case MfSetPixel():
        _clipSync();
        final p = _pt(rec.x, rec.y);
        _c.drawRect(
          ui.Rect.fromLTWH(p.dx, p.dy, _devicePx, _devicePx),
          ui.Paint()..color = _color(rec.color),
        );
      case MfPathRecord():
        _pathOp(rec.op);
      case MfSelectClipPath():
        final p = _takePath();
        if (p != null) {
          p.fillType = _fillType;
          _combineClip(p, rec.mode);
        }
      case MfClipRect():
        _combineClip(
          _rectPath(rec.left, rec.top, rec.right, rec.bottom),
          rec.exclude ? Gdi.rgnDiff : Gdi.rgnAnd,
        );
      case MfOffsetClip():
        final clip = _dc.clip;
        if (clip != null) {
          final m = _m;
          final dx = m.a * rec.dx + m.c * rec.dy;
          final dy = m.b * rec.dx + m.d * rec.dy;
          _dc.clip = clip.shift(ui.Offset(dx, dy));
        }
      case MfSetClipRegion():
        final rects = rec.rects;
        if (rects == null) {
          if (rec.mode == Gdi.rgnCopy) _dc.clip = null;
        } else {
          _combineClip(_rectsPath(rects, logical: rec.logical), rec.mode);
        }
      case MfRegionPaint():
        _regionPaint(rec);
      case MfText():
        _text(rec);
      case MfBlit():
        if (_isMaskPair(records, i)) {
          _maskPair(rec, records[i + 1] as MfBlit);
          return 2;
        }
        _blit(rec);
      case MfGradientFill():
        _gradient(rec);
    }
    return 1;
  }

  void _orgExt(MfSetOrgExt r) {
    final dc = _dc;
    final x = r.x.toDouble(), y = r.y.toDouble();
    switch (r.kind) {
      case MfOrgExt.windowOrg:
        dc.wox = x;
        dc.woy = y;
      case MfOrgExt.windowExt:
        if (x == 0 || y == 0) return;
        dc.wex = x;
        dc.wey = y;
      case MfOrgExt.viewportOrg:
        dc.vox = x;
        dc.voy = y;
      case MfOrgExt.viewportExt:
        if (x == 0 || y == 0) return;
        dc.vex = x;
        dc.vey = y;
      case MfOrgExt.offsetWindowOrg:
        dc.wox += x;
        dc.woy += y;
      case MfOrgExt.offsetViewportOrg:
        dc.vox += x;
        dc.voy += y;
    }
    _dirty();
  }

  void _scaleExt(MfScaleExt r) {
    if (r.xDenom == 0 || r.yDenom == 0 || r.xNum == 0 || r.yNum == 0) return;
    final fx = r.xNum / r.xDenom, fy = r.yNum / r.yDenom;
    if (r.viewport) {
      _dc.vex *= fx;
      _dc.vey *= fy;
    } else {
      _dc.wex *= fx;
      _dc.wey *= fy;
    }
    _dirty();
  }

  void _setValue(MfSetValue r) {
    final dc = _dc;
    final v = r.value;
    switch (r.what) {
      case MfValue.bkMode:
        dc.bkMode = v;
      case MfValue.mapMode:
        if (v >= Gdi.mmText && v <= Gdi.mmAnisotropic) {
          dc.mapMode = v;
          _dirty();
        }
      case MfValue.polyFillMode:
        dc.polyFill = v;
      case MfValue.rop2:
        dc.rop2 = v;
      case MfValue.stretchBltMode:
        dc.stretch = v;
      case MfValue.textAlign:
        dc.textAlign = v;
      case MfValue.arcDirection:
        dc.arcDirection = v;
      case MfValue.bkColor:
        dc.bkColor = v;
      case MfValue.textColor:
        dc.textColor = v;
      case MfValue.miterLimit:
        dc.miter = v <= 0 ? 10 : v.toDouble();
    }
  }

  void _restore(int n) {
    final index = n < 0 ? _saved.length + n : n - 1;
    if (index < 0 || index >= _saved.length) return;
    _dc = _saved[index];
    _saved.length = index;
    _dirty();
  }

  void _worldTransform(MfWorldTransform r) {
    final x = _Affine(r.m11, r.m12, r.m21, r.m22, r.dx, r.dy);
    if (!x.isFinite) return;
    final w = _dc.world;
    _dc.world = switch (r.mode) {
      MfXformMode.identity => _Affine.identity,
      MfXformMode.leftMultiply => w.times(x),
      MfXformMode.rightMultiply => x.times(w),
      MfXformMode.set => x,
    };
    _dirty();
  }

  void _select(int index) {
    final o = index < 0 ? _stockObject(-index - 1) : _objects[index];
    switch (o) {
      case MfPen():
        _dc.pen = o;
      case MfBrush():
        _dc.brush = o;
      case MfFont():
        _dc.font = o;
      default:
        break;
    }
  }

  MfBrush? _brushAt(int? index) {
    if (index == null) return _dc.brush;
    final o = index < 0 ? _stockObject(-index - 1) : _objects[index];
    return o is MfBrush ? o : null;
  }

  // --- lines and shapes ----------------------------------------------------

  /// Starts a bracket figure at the current position if none is open.
  void _ensureOpen(ui.Path b) {
    if (_bracketOpen) return;
    final p = _pt(_dc.cpx, _dc.cpy);
    b.moveTo(p.dx, p.dy);
    _bracketOpen = true;
  }

  void _lineTo(double x, double y) {
    final to = _pt(x, y);
    final b = _bracket;
    if (b != null) {
      _ensureOpen(b);
      b.lineTo(to.dx, to.dy);
    } else {
      final from = _pt(_dc.cpx, _dc.cpy);
      _clipSync();
      _stroke(
        ui.Path()
          ..moveTo(from.dx, from.dy)
          ..lineTo(to.dx, to.dy),
      );
    }
    _dc.cpx = x;
    _dc.cpy = y;
  }

  void _poly(MfPoly r) {
    final pts = r.points;
    final n = pts.length ~/ 2;
    if (n == 0) return;
    final m = _m;
    double px(int i) => m.x(pts[i * 2].toDouble(), pts[i * 2 + 1].toDouble());
    double py(int i) => m.y(pts[i * 2].toDouble(), pts[i * 2 + 1].toDouble());
    switch (r.kind) {
      case MfPolyKind.polygon:
      case MfPolyKind.polyline:
        final p = ui.Path()..fillType = _fillType;
        p.moveTo(px(0), py(0));
        for (var i = 1; i < n; i++) {
          p.lineTo(px(i), py(i));
        }
        if (r.kind == MfPolyKind.polygon) {
          p.close();
          _figure(p);
        } else {
          _figure(p, fill: false);
        }
      case MfPolyKind.polyBezier:
        final p = ui.Path()..moveTo(px(0), py(0));
        for (var i = 1; i + 2 < n; i += 3) {
          p.cubicTo(px(i), py(i), px(i + 1), py(i + 1), px(i + 2), py(i + 2));
        }
        _figure(p, fill: false);
      case MfPolyKind.polylineTo:
      case MfPolyKind.polyBezierTo:
        final b = _bracket;
        final p = b ?? ui.Path();
        if (b != null) {
          _ensureOpen(b);
        } else {
          final from = _pt(_dc.cpx, _dc.cpy);
          p.moveTo(from.dx, from.dy);
        }
        var last = -1;
        if (r.kind == MfPolyKind.polylineTo) {
          for (var i = 0; i < n; i++) {
            p.lineTo(px(i), py(i));
          }
          last = n - 1;
        } else {
          for (var i = 0; i + 2 < n; i += 3) {
            p.cubicTo(px(i), py(i), px(i + 1), py(i + 1), px(i + 2), py(i + 2));
            last = i + 2;
          }
        }
        if (b == null) {
          _clipSync();
          _stroke(p);
        }
        if (last >= 0) {
          _dc.cpx = pts[last * 2].toDouble();
          _dc.cpy = pts[last * 2 + 1].toDouble();
        }
    }
  }

  void _polyPoly(MfPolyPoly r) {
    final m = _m;
    final pts = r.points;
    final p = ui.Path()..fillType = _fillType;
    var at = 0;
    for (final count in r.counts) {
      if (count <= 0) continue;
      if (at + count > pts.length ~/ 2) break;
      for (var i = 0; i < count; i++) {
        final x = pts[(at + i) * 2].toDouble();
        final y = pts[(at + i) * 2 + 1].toDouble();
        if (i == 0) {
          p.moveTo(m.x(x, y), m.y(x, y));
        } else {
          p.lineTo(m.x(x, y), m.y(x, y));
        }
      }
      if (r.closed) p.close();
      at += count;
    }
    _figure(p, fill: r.closed);
  }

  void _polyDraw(MfPolyDraw r) {
    final m = _m;
    final pts = r.points;
    final n = math.min(pts.length ~/ 2, r.types.length);
    final b = _bracket;
    final p = b ?? ui.Path();
    if (b != null) {
      _ensureOpen(b);
    } else {
      final from = _pt(_dc.cpx, _dc.cpy);
      p.moveTo(from.dx, from.dy);
    }
    var startX = _dc.cpx, startY = _dc.cpy;
    var i = 0;
    while (i < n) {
      final t = r.types[i];
      final x = pts[i * 2].toDouble(), y = pts[i * 2 + 1].toDouble();
      switch (t & ~Gdi.ptCloseFigure) {
        case Gdi.ptMoveTo:
          p.moveTo(m.x(x, y), m.y(x, y));
          startX = x;
          startY = y;
          _dc.cpx = x;
          _dc.cpy = y;
          i++;
        case Gdi.ptBezierTo:
          if (i + 2 >= n) {
            i = n;
            break;
          }
          final x1 = pts[(i + 1) * 2].toDouble(),
              y1 = pts[(i + 1) * 2 + 1].toDouble();
          final x2 = pts[(i + 2) * 2].toDouble(),
              y2 = pts[(i + 2) * 2 + 1].toDouble();
          p.cubicTo(
            m.x(x, y),
            m.y(x, y),
            m.x(x1, y1),
            m.y(x1, y1),
            m.x(x2, y2),
            m.y(x2, y2),
          );
          _dc.cpx = x2;
          _dc.cpy = y2;
          if (r.types[i + 2] & Gdi.ptCloseFigure != 0) {
            p.close();
            _dc.cpx = startX;
            _dc.cpy = startY;
          }
          i += 3;
        default: // PT_LINETO
          p.lineTo(m.x(x, y), m.y(x, y));
          _dc.cpx = x;
          _dc.cpy = y;
          if (t & Gdi.ptCloseFigure != 0) {
            p.close();
            _dc.cpx = startX;
            _dc.cpy = startY;
          }
          i++;
      }
    }
    if (b == null) {
      _clipSync();
      _stroke(p);
    }
  }

  void _shape(MfShape r) {
    final l = math.min(r.left, r.right).toDouble();
    final rt = math.max(r.left, r.right).toDouble();
    final t = math.min(r.top, r.bottom).toDouble();
    final bt = math.max(r.top, r.bottom).toDouble();
    final m = _m;
    final insideFrame =
        _dc.pen.lineStyle == Gdi.psInsideFrame && _penWidth(_dc.pen) > 1;
    ui.Path build(double inset) {
      if (m.axisAligned) {
        var rect = ui.Rect.fromPoints(m.apply(l, t), m.apply(rt, bt));
        if (inset > 0) rect = rect.deflate(inset);
        return switch (r.kind) {
          MfShapeKind.rectangle => ui.Path()..addRect(rect),
          MfShapeKind.ellipse => ui.Path()..addOval(rect),
          MfShapeKind.roundRect =>
            ui.Path()..addRRect(
              ui.RRect.fromRectXY(
                rect,
                (r.cornerW.abs() / 2 * m.a.abs()).clamp(0, rect.width / 2),
                (r.cornerH.abs() / 2 * m.d.abs()).clamp(0, rect.height / 2),
              ),
            ),
        };
      }
      final rect = ui.Rect.fromLTRB(l, t, rt, bt);
      final logical = switch (r.kind) {
        MfShapeKind.rectangle => ui.Path()..addRect(rect),
        MfShapeKind.ellipse => ui.Path()..addOval(rect),
        MfShapeKind.roundRect =>
          ui.Path()..addRRect(
            ui.RRect.fromRectXY(
              rect,
              (r.cornerW.abs() / 2).clamp(0, rect.width / 2),
              (r.cornerH.abs() / 2).clamp(0, rect.height / 2),
            ),
          ),
      };
      return logical.transform(m.matrix4);
    }

    final path = build(0);
    if (insideFrame && _bracket == null) {
      _clipSync();
      _fill(path);
      _stroke(build(_penWidth(_dc.pen) / 2));
      return;
    }
    _figure(path);
  }

  /// Start angle and sweep (radians, the parametric angle of `addArc`) of a
  /// GDI arc in box [rect] from radial ([x1], [y1]) to ([x2], [y2]).
  (double, double) _arcAngles(
    ui.Rect rect,
    double x1,
    double y1,
    double x2,
    double y2,
  ) {
    final cx = rect.center.dx, cy = rect.center.dy;
    final rx = rect.width / 2, ry = rect.height / 2;
    final t1 = math.atan2((y1 - cy) / ry, (x1 - cx) / rx);
    final t2 = math.atan2((y2 - cy) / ry, (x2 - cx) / rx);
    // Counter-clockwise as displayed (y down) by default; a flipped
    // transform reverses what "as displayed" means in logical space.
    final ccw = _dc.arcDirection != Gdi.adClockwise;
    final decreasing = ccw == (_m.det > 0);
    const full = 2 * math.pi;
    double sweep;
    if (decreasing) {
      sweep = -((t1 - t2) % full);
      if (sweep.abs() < 1e-9) sweep = -full;
    } else {
      sweep = (t2 - t1) % full;
      if (sweep.abs() < 1e-9) sweep = full;
    }
    if (sweep.abs() >= full - 1e-6) {
      // A whole turn: just short of it, so arcTo keeps its start point.
      sweep = sweep < 0 ? -(full - 1e-4) : full - 1e-4;
    }
    return (t1, sweep);
  }

  void _arc(MfArc r) {
    final rect = ui.Rect.fromLTRB(
      math.min(r.left, r.right).toDouble(),
      math.min(r.top, r.bottom).toDouble(),
      math.max(r.left, r.right).toDouble(),
      math.max(r.top, r.bottom).toDouble(),
    );
    if (rect.width <= 0 || rect.height <= 0) return;
    final (start, sweep) = _arcAngles(
      rect,
      r.x1.toDouble(),
      r.y1.toDouble(),
      r.x2.toDouble(),
      r.y2.toDouble(),
    );
    final m4 = _m.matrix4;
    final end = start + sweep;
    final endX = rect.center.dx + rect.width / 2 * math.cos(end);
    final endY = rect.center.dy + rect.height / 2 * math.sin(end);
    switch (r.kind) {
      case MfArcKind.arc:
        _figure(
          (ui.Path()..addArc(rect, start, sweep)).transform(m4),
          fill: false,
        );
      case MfArcKind.chord:
        _figure(
          (ui.Path()
                ..addArc(rect, start, sweep)
                ..close())
              .transform(m4),
        );
      case MfArcKind.pie:
        _figure(
          (ui.Path()
                ..moveTo(rect.center.dx, rect.center.dy)
                ..arcTo(rect, start, sweep, false)
                ..close())
              .transform(m4),
        );
      case MfArcKind.arcTo:
        final seg =
            (ui.Path()
                  ..moveTo(_dc.cpx, _dc.cpy)
                  ..arcTo(rect, start, sweep, false))
                .transform(m4);
        final b = _bracket;
        if (b != null) {
          _ensureOpen(b);
          b.extendWithPath(seg, ui.Offset.zero);
        } else {
          _clipSync();
          _stroke(seg);
        }
        _dc.cpx = endX;
        _dc.cpy = endY;
    }
  }

  void _angleArc(MfAngleArc r) {
    final cx = r.x.toDouble(), cy = r.y.toDouble(), rad = r.radius;
    if (rad <= 0) return;
    final a = r.start * math.pi / 180, s = r.sweep * math.pi / 180;
    final rect = ui.Rect.fromCircle(center: ui.Offset(cx, cy), radius: rad);
    final seg =
        (ui.Path()
              ..moveTo(_dc.cpx, _dc.cpy)
              ..arcTo(rect, -a, -s, false))
            .transform(_m.matrix4);
    final b = _bracket;
    if (b != null) {
      _ensureOpen(b);
      b.extendWithPath(seg, ui.Offset.zero);
    } else {
      _clipSync();
      _stroke(seg);
    }
    _dc.cpx = cx + rad * math.cos(a + s);
    _dc.cpy = cy - rad * math.sin(a + s);
  }

  // --- paths ---------------------------------------------------------------

  ui.Path? _takePath() {
    var p = _path;
    if (p == null && _bracket != null) {
      // FillPath and friends close an unfinished bracket.
      p = _bracket;
      _bracket = null;
    }
    _path = null;
    return p;
  }

  void _pathOp(MfPathOp op) {
    switch (op) {
      case MfPathOp.begin:
        _bracket = ui.Path();
        _bracketOpen = false;
        _path = null;
        _pathWidened = false;
      case MfPathOp.end:
        if (_bracket != null) {
          _path = _bracket;
          _bracket = null;
        }
      case MfPathOp.closeFigure:
        _bracket?.close();
        _bracketOpen = false;
      case MfPathOp.abort:
        _bracket = null;
        _path = null;
      case MfPathOp.flatten:
        break;
      case MfPathOp.widen:
        _pathWidened = true;
      case MfPathOp.fill:
      case MfPathOp.stroke:
      case MfPathOp.strokeAndFill:
        final widened = _pathWidened;
        _pathWidened = false;
        final p = _takePath();
        if (p == null) return;
        p.fillType = _fillType;
        _clipSync();
        if (widened && op != MfPathOp.stroke) {
          // A widened path is the pen's outline: approximated by stroking it
          // with the pen width in the brush colour.
          final br = _dc.brush;
          if (!br.isNull) {
            _stroke(
              p,
              MfPen(
                style: _dc.pen.style & ~Gdi.psStyleMask,
                width: _dc.pen.width,
                color: br.color,
              ),
            );
          }
          return;
        }
        if (op != MfPathOp.stroke) _fill(p);
        if (op != MfPathOp.fill) _stroke(p);
    }
  }

  // --- regions -------------------------------------------------------------

  void _regionPaint(MfRegionPaint r) {
    if (r.rects.isEmpty || r.op == MfRegionOp.invert) return;
    final path = _rectsPath(r.rects, logical: true);
    _clipSync();
    switch (r.op) {
      case MfRegionOp.fill:
        final br = _brushAt(r.brush);
        if (br != null) _fill(path, br);
      case MfRegionOp.paint:
        _fill(path);
      case MfRegionOp.frame:
        final br = _brushAt(r.brush);
        if (br == null || br.isNull) return;
        final m = _m;
        final w = math.max(
          1.0,
          math.max(r.frameW.abs() * m.a.abs(), r.frameH.abs() * m.d.abs()),
        );
        final outline = ui.Path();
        for (var i = 0; i + 3 < r.rects.length; i += 4) {
          final rect = ui.Rect.fromPoints(
            _pt(r.rects[i], r.rects[i + 1]),
            _pt(r.rects[i + 2], r.rects[i + 3]),
          );
          outline.addRect(rect.deflate(w / 2));
        }
        _c.drawPath(
          outline,
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = w
            ..color = _color(br.color),
        );
      case MfRegionOp.invert:
        break;
    }
  }

  // --- text ----------------------------------------------------------------

  static final RegExp _controlChars = RegExp('[\u0000-\u001F]');

  static String _decodeAnsi(Uint8List bytes, int charSet) {
    if (charSet == Gdi.ansiCharset || charSet == Gdi.defaultCharset) {
      return decodeCp1252(bytes);
    }
    // Symbol fonts keep their codes; other 8-bit pages read as Latin-1.
    return String.fromCharCodes(bytes);
  }

  void _text(MfText t) {
    if (_dc.rop2 == Gdi.r2Nop || _bracket != null) return;
    final opts = t.options;
    final font = _dc.font;
    final rect = t.rect;
    final rectPath = rect == null
        ? null
        : _rectPath(rect[0], rect[1], rect[2], rect[3]);
    _clipSync();
    if (rectPath != null && opts & Gdi.etoOpaque != 0) {
      _c.drawPath(rectPath, ui.Paint()..color = _color(_dc.bkColor));
    }
    if (opts & Gdi.etoGlyphIndex != 0) return;
    final raw = t.text ?? _decodeAnsi(t.ansi ?? Uint8List(0), font.charSet);
    final chars = raw.length;
    final text = raw.replaceAll(_controlChars, '');
    if (text.isEmpty) return;

    final m = _m;
    final updateCp = _dc.textAlign & Gdi.taUpdateCp != 0;
    final rx = updateCp ? _dc.cpx : t.x.toDouble();
    final ry = updateCp ? _dc.cpy : t.y.toDouble();
    final origin = m.apply(rx, ry);
    final xLen = math.sqrt(m.a * m.a + m.b * m.b);
    final yLen = math.sqrt(m.c * m.c + m.d * m.d);
    final h = font.height;
    final em = h < 0 ? -h.toDouble() : (h > 0 ? h * 0.85 : 0.0);
    var fontPx = em > 0 ? em * yLen : 12 * _devicePx;
    if (!fontPx.isFinite || fontPx < 0.2) return;
    fontPx = math.min(fontPx, 4000);

    var angle = m.axisAligned ? 0.0 : math.atan2(m.b, m.a);
    angle -= font.escapement * math.pi / 1800;

    final weight = font.weight <= 0
        ? ui.FontWeight.w400
        : ui.FontWeight.values[((font.weight / 100).round() - 1).clamp(0, 8)];
    final family = fonts.familyFor(font.face.isEmpty ? null : font.face);
    final decorations = [
      if (font.underline) ui.TextDecoration.underline,
      if (font.strikeOut) ui.TextDecoration.lineThrough,
    ];
    final builder =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              fontFamily: family,
              fontSize: fontPx,
              textDirection: ui.TextDirection.ltr,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: _color(_rop2Color(_dc.textColor)),
              fontFamily: family,
              fontSize: fontPx,
              fontWeight: weight,
              fontStyle: font.italic
                  ? ui.FontStyle.italic
                  : ui.FontStyle.normal,
              decoration: decorations.isEmpty
                  ? null
                  : ui.TextDecoration.combine(decorations),
            ),
          )
          ..addText(text);
    final para = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    final natural = para.maxIntrinsicWidth;

    var sx = 1.0;
    final dx = t.dx;
    if (dx != null && chars >= 2 && natural > 0) {
      final pdy = opts & Gdi.etoPdy != 0;
      var sum = 0;
      for (var i = 0; i < dx.length; i += pdy ? 2 : 1) {
        sum += dx[i];
      }
      final target = sum.abs() * xLen;
      if (target > 0) sx = (target / natural).clamp(0.5, 2.0);
    }
    final w = natural * sx;
    final align = _dc.textAlign;
    final x0 = switch (align & Gdi.taCenter) {
      Gdi.taCenter => -w / 2,
      Gdi.taRight => -w,
      _ => 0.0,
    };
    final y0 = switch (align & Gdi.taBaseline) {
      Gdi.taBaseline => -para.alphabeticBaseline,
      Gdi.taBottom => -para.height,
      _ => 0.0,
    };
    final c = _c;
    c.save();
    if (rectPath != null && opts & Gdi.etoClipped != 0) c.clipPath(rectPath);
    c.translate(origin.dx, origin.dy);
    if (angle != 0) c.rotate(angle);
    if (_dc.bkMode == Gdi.opaque && opts & Gdi.etoOpaque == 0) {
      c.drawRect(
        ui.Rect.fromLTWH(x0, y0, w, para.height),
        ui.Paint()..color = _color(_dc.bkColor),
      );
    }
    c.translate(x0, y0);
    if (sx != 1) c.scale(sx, 1);
    c.drawParagraph(para, ui.Offset.zero);
    c.restore();
    para.dispose();

    if (updateCp) {
      final inv = m.inverse;
      if (inv != null) {
        final vx = w * math.cos(angle), vy = w * math.sin(angle);
        final sign = align & Gdi.taCenter == Gdi.taRight ? -1 : 1;
        _dc.cpx += sign * (inv.a * vx + inv.c * vy);
        _dc.cpy += sign * (inv.b * vx + inv.d * vy);
      }
    }
  }

  // --- bitmaps -------------------------------------------------------------

  final Map<MfDib, DibInfo?> _dibInfo = {};

  DibInfo? _info(MfDib dib) =>
      _dibInfo.putIfAbsent(dib, () => parseDibInfo(dib.info));

  /// Draws [img]'s [src] (in its own pixels) onto the logical rectangle
  /// ([x], [y], [w], [h]) mapped by [base] (default: logical to output).
  void _drawImage(
    ui.Image img,
    ui.Rect src,
    double x,
    double y,
    double w,
    double h,
    ui.Paint paint, {
    _Affine? base,
  }) {
    if (src.width == 0 || src.height == 0 || w == 0 || h == 0) return;
    final kx = w / src.width, ky = h / src.height;
    final full = (base ?? _m).times(
      _Affine(kx, 0, 0, ky, x - src.left * kx, y - src.top * ky),
    );
    if (!full.isFinite) return;
    final bounds = ui.Rect.fromLTWH(
      0,
      0,
      img.width.toDouble(),
      img.height.toDouble(),
    );
    final clipped = src.intersect(bounds);
    if (clipped.width <= 0 || clipped.height <= 0) return;
    final upscale = full.scale > 1.5;
    paint.filterQuality = upscale && _dc.stretch != Gdi.halftone
        ? ui.FilterQuality.none
        : ui.FilterQuality.medium;
    _c.save();
    _c.transform(full.matrix4);
    _c.drawImageRect(img, clipped, clipped, paint);
    _c.restore();
  }

  /// The source rectangle of [b] in [img] pixels, normalised, and whether it
  /// was mirrored horizontally / vertically.
  (ui.Rect, bool, bool)? _srcRect(MfBlit b, MfDib dib, ui.Image img) {
    final info = _info(dib);
    final dw = info != null && info.width > 0 ? info.width : img.width;
    final dh = info != null && info.height > 0 ? info.height : img.height;
    var sx = b.srcX.toDouble(), sy = b.srcY.toDouble();
    var sw = b.srcW.toDouble(), sh = b.srcH.toDouble();
    if (sw == 0 || sh == 0) {
      sx = 0;
      sy = 0;
      sw = dw.toDouble();
      sh = dh.toDouble();
    }
    var flipX = false, flipY = false;
    if (sw < 0) {
      sx += sw;
      sw = -sw;
      flipX = true;
    }
    if (sh < 0) {
      sy += sh;
      sh = -sh;
      flipY = true;
    }
    if ((b.kind == MfBlitKind.dibits || b.kind == MfBlitKind.toDevice) &&
        info != null &&
        !info.topDown) {
      // StretchDIBits measures a bottom-up DIB from its lower-left corner.
      sy = dh - sy - sh;
    }
    final kx = img.width / dw, ky = img.height / dh;
    return (ui.Rect.fromLTWH(sx * kx, sy * ky, sw * kx, sh * ky), flipX, flipY);
  }

  /// Draws [b]'s bitmap [img] with [paint].
  void _drawBlitImage(MfBlit b, ui.Image img, ui.Paint paint) {
    final s = _srcRect(b, b.dib!, img);
    if (s == null) return;
    final (src, flipX, flipY) = s;
    var x = b.dstX.toDouble(), y = b.dstY.toDouble();
    var w = b.dstW.toDouble(), h = b.dstH.toDouble();
    _Affine? base;
    if (b.kind == MfBlitKind.toDevice && mf.format == MetafileFormat.emf) {
      // One device pixel per bitmap pixel.
      final o = _pt(x, y);
      base = _Affine.identity;
      x = o.dx;
      y = o.dy;
      w = b.srcW.abs() * _out.a.abs();
      h = b.srcH.abs() * _out.d.abs();
    }
    if (flipX) {
      x += w;
      w = -w;
    }
    if (flipY) {
      y += h;
      h = -h;
    }
    _drawImage(img, src, x, y, w, h, paint, base: base);
  }

  ui.Path _dstPath(MfBlit b) =>
      _rectPath(b.dstX, b.dstY, b.dstX + b.dstW, b.dstY + b.dstH);

  void _blit(MfBlit b) {
    if (_bracket != null) return;
    _clipSync();
    final rop = Gdi.rop3(b.rop);
    final dib = b.dib;
    switch (rop) {
      case Gdi.ropBlackness:
        _c.drawPath(
          _dstPath(b),
          ui.Paint()..color = const ui.Color(0xFF000000),
        );
        return;
      case Gdi.ropWhiteness:
        _c.drawPath(
          _dstPath(b),
          ui.Paint()..color = const ui.Color(0xFFFFFFFF),
        );
        return;
      case Gdi.ropDstInvert:
      case Gdi.ropNop:
      case Gdi.ropPatInvert:
        return;
      case Gdi.ropPatCopy:
      case Gdi.ropPatPaint:
        _fill(_dstPath(b));
        return;
    }
    if (dib == null) {
      // A pattern blit with a raster operation that needs a source: the
      // brush is the best guess.
      if (rop != Gdi.ropSrcCopy) _fill(_dstPath(b));
      return;
    }
    final img = images[_blitKey(b)];
    if (img == null) return;
    final paint = ui.Paint();
    switch (b.kind) {
      case MfBlitKind.alphaBlend:
        paint.color = ui.Color.fromARGB(b.extra & 0xFF, 255, 255, 255);
      case MfBlitKind.mask:
        final mask = b.mask == null
            ? null
            : images[(b.mask!, DibVariant.lumaMask, 0)];
        if (mask != null) {
          _c.saveLayer(_dstPath(b).getBounds(), ui.Paint());
          _drawBlitImage(b, img, paint);
          _drawBlitImage(
            MfBlit(
              kind: MfBlitKind.blt,
              rop: b.rop,
              dstX: b.dstX,
              dstY: b.dstY,
              dstW: b.dstW,
              dstH: b.dstH,
              srcX: 0,
              srcY: 0,
              srcW: b.srcW,
              srcH: b.srcH,
              dib: b.mask,
            ),
            mask,
            ui.Paint()..blendMode = ui.BlendMode.dstIn,
          );
          _c.restore();
          return;
        }
      default:
        switch (rop) {
          case Gdi.ropNotSrcCopy:
            paint.colorFilter = const ui.ColorFilter.matrix([
              -1, 0, 0, 0, 255, //
              0, -1, 0, 0, 255,
              0, 0, -1, 0, 255,
              0, 0, 0, 1, 0,
            ]);
          case Gdi.ropSrcAnd:
            paint.blendMode = ui.BlendMode.multiply;
          case Gdi.ropSrcPaint:
            paint.blendMode = ui.BlendMode.screen;
          case Gdi.ropSrcInvert:
            paint.blendMode = ui.BlendMode.difference;
        }
    }
    _drawBlitImage(b, img, paint);
  }

  /// SRCAND mask + SRCPAINT picture: the picture where the mask is dark.
  void _maskPair(MfBlit mask, MfBlit picture) {
    if (_bracket != null) return;
    final img = images[(picture.dib!, DibVariant.normal, 0)];
    final m = images[(mask.dib!, DibVariant.inverseLumaMask, 0)];
    if (img == null || m == null) {
      _blit(mask);
      _blit(picture);
      return;
    }
    _clipSync();
    _c.saveLayer(_dstPath(picture).getBounds().inflate(1), ui.Paint());
    _drawBlitImage(picture, img, ui.Paint());
    _drawBlitImage(mask, m, ui.Paint()..blendMode = ui.BlendMode.dstIn);
    _c.restore();
  }

  // --- gradients -----------------------------------------------------------

  void _gradient(MfGradientFill g) {
    if (_bracket != null) return;
    final v = g.vertices;
    final nv = v.length ~/ 6;
    ui.Color col(int i) => ui.Color.fromARGB(
      255,
      v[i * 6 + 2] >> 8,
      v[i * 6 + 3] >> 8,
      v[i * 6 + 4] >> 8,
    );
    _clipSync();
    final idx = g.indices;
    if (g.mode == 2) {
      if (nv > 65535) return;
      final m = _m;
      final positions = [
        for (var i = 0; i < nv; i++)
          m.apply(v[i * 6].toDouble(), v[i * 6 + 1].toDouble()),
      ];
      final colors = [for (var i = 0; i < nv; i++) col(i)];
      final indices = <int>[
        for (final i in idx)
          if (i >= 0 && i < nv) i,
      ];
      if (indices.length != idx.length || indices.length < 3) return;
      final vertices = ui.Vertices(
        ui.VertexMode.triangles,
        positions,
        colors: colors,
        indices: indices,
      );
      _c.drawVertices(vertices, ui.BlendMode.dst, ui.Paint());
      vertices.dispose();
      return;
    }
    final m4 = _m.matrix4;
    for (var k = 0; k + 1 < idx.length; k += 2) {
      final a = idx[k], b = idx[k + 1];
      if (a < 0 || a >= nv || b < 0 || b >= nv) continue;
      final x1 = v[a * 6].toDouble(), y1 = v[a * 6 + 1].toDouble();
      final x2 = v[b * 6].toDouble(), y2 = v[b * 6 + 1].toDouble();
      final rect = ui.Rect.fromLTRB(
        math.min(x1, x2),
        math.min(y1, y2),
        math.max(x1, x2),
        math.max(y1, y2),
      );
      if (rect.isEmpty) continue;
      final horizontal = g.mode == 0;
      final shader = ui.Gradient.linear(
        ui.Offset(x1, y1),
        horizontal ? ui.Offset(x2, y1) : ui.Offset(x1, y2),
        [col(a), col(b)],
      );
      _c.save();
      _c.transform(m4);
      _c.drawRect(rect, ui.Paint()..shader = shader);
      _c.restore();
    }
  }
}
