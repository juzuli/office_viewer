import 'dart:math' as math;
import 'dart:typed_data';

import '../file.dart';
import '../filters/flate.dart';
import '../lexer.dart';
import '../objects.dart';
import '../parser.dart';
import '../structure/page_tree.dart';
import 'fonts.dart';

/// How far (0..1) a glyph box's horizontal range moves from the advance
/// box towards the glyph's ink (known for embedded TrueType): keeps
/// highlights of narrow glyphs from spilling into their neighbours while
/// staying contiguous across a word.
const double _inkBlend = 0.3;

/// One shown glyph in part points (top-left origin, after page rotation).
final class TextGlyph {
  TextGlyph({
    required this.text,
    required this.ox,
    required this.oy,
    required this.ex,
    required this.ey,
    required this.l,
    required this.t,
    required this.r,
    required this.b,
    required this.size,
    required this.dx,
    required this.dy,
    required this.isSpace,
  });

  final String text;

  /// Glyph origin and the end of its advance.
  final double ox, oy, ex, ey;

  /// Bounding box.
  final double l, t, r, b;

  /// Font size in part points.
  final double size;

  /// Unit vector of the writing direction.
  final double dx, dy;
  final bool isSpace;
}

List<double> _mul(List<double> a, List<double> b) => [
  a[0] * b[0] + a[1] * b[2],
  a[0] * b[1] + a[1] * b[3],
  a[2] * b[0] + a[3] * b[2],
  a[2] * b[1] + a[3] * b[3],
  a[4] * b[0] + a[5] * b[2] + b[4],
  a[4] * b[1] + a[5] * b[3] + b[5],
];

final class _GState {
  _GState(this.ctm);
  List<double> ctm;
  double tc = 0, tw = 0, th = 1, tl = 0, fs = 0, rise = 0;
  PdfFont? font;

  _GState copy() {
    final g = _GState(List.of(ctm));
    g.tc = tc;
    g.tw = tw;
    g.th = th;
    g.tl = tl;
    g.fs = fs;
    g.rise = rise;
    g.font = font;
    return g;
  }
}

/// A cache of loaded fonts shared by the pages of one document.
final class FontCache {
  final Map<Object, PdfFont> _fonts = {};
  PdfFont? _fallback;

  PdfFont forDict(PdfFile file, PdfObject? entry) {
    final key = entry is PdfRef ? entry.num : file.dictOf(entry);
    if (key == null) return fallback(file);
    final cached = _fonts[key];
    if (cached != null) return cached;
    final d = file.dictOf(entry);
    if (d == null) return fallback(file);
    final f = PdfFont.load(file, d);
    if (_fonts.length > 512) _fonts.clear();
    _fonts[key] = f;
    return f;
  }

  PdfFont fallback(PdfFile file) => _fallback ??= PdfFont.load(
    file,
    PdfDict({
      'Subtype': const PdfName('Type1'),
      'BaseFont': const PdfName('Helvetica'),
    }),
  );
}

/// Interprets a page's content streams and returns the shown glyphs in
/// stream order.
List<TextGlyph> extractGlyphs(PdfFile file, PdfPage page, FontCache fonts) {
  final it = _Interpreter(file, page, fonts);
  return it.run();
}

final class _Interpreter {
  _Interpreter(this.file, this.page, this.fonts)
    : limits = file.limits,
      _pageMatrix = page.toPartMatrix;

  final PdfFile file;
  final PdfPage page;
  final FontCache fonts;
  final PdfLimits limits;
  final List<double> _pageMatrix;
  final List<TextGlyph> glyphs = [];
  final Set<int> _activeForms = {};
  int _ops = 0;
  bool _stop = false;

  List<double> _tm = [1, 0, 0, 1, 0, 0];
  List<double> _tlm = [1, 0, 0, 1, 0, 0];

  List<TextGlyph> run() {
    final c = file.resolve(page.dict['Contents']);
    final streams = <PdfStream>[];
    if (c is PdfStream) {
      streams.add(c);
    } else if (c is PdfArray) {
      for (final o in c.items) {
        final s = file.resolve(o);
        if (s is PdfStream) streams.add(s);
      }
    }
    final b = BytesBuilder(copy: false);
    var total = 0;
    for (final s in streams) {
      final d = file.streamData(s);
      total += d.length;
      if (total > limits.maxStreamBytes) {
        throw PdfLimitException('page content too large');
      }
      b.add(d);
      b.addByte(0x0A);
    }
    _exec(b.takeBytes(), page.resources, _GState([1, 0, 0, 1, 0, 0]), 0);
    return glyphs;
  }

  double _n(List<PdfObject> ops, int i) {
    if (i < 0 || i >= ops.length) return 0;
    final o = ops[i];
    if (o is PdfNum) {
      final v = o.doubleValue;
      return v.isFinite ? v : 0;
    }
    return 0;
  }

  void _exec(Uint8List data, PdfDict? resources, _GState state, int depth) {
    final lexer = Lexer(data);
    final parser = PdfParser(lexer, limits: limits)..allowRefs = false;
    final ops = <PdfObject>[];
    final stack = <_GState>[];
    var gs = state;
    while (!_stop) {
      PdfObject o;
      try {
        o = parser.parseObject();
      } on PdfParseException {
        break;
      }
      if (o is! PdfKeyword) {
        if (ops.length > 8192) ops.clear();
        ops.add(o);
        continue;
      }
      final op = o.value;
      if (op.isEmpty) break;
      if (++_ops > limits.maxContentOperators || glyphs.length > 4000000) {
        _stop = true;
        break;
      }
      switch (op) {
        case 'q':
          if (stack.length < 256) stack.add(gs.copy());
        case 'Q':
          if (stack.isNotEmpty) gs = stack.removeLast();
        case 'cm':
          if (ops.length >= 6) {
            gs.ctm = _mul([
              _n(ops, 0),
              _n(ops, 1),
              _n(ops, 2),
              _n(ops, 3),
              _n(ops, 4),
              _n(ops, 5),
            ], gs.ctm);
          }
        case 'BT':
          _tm = [1, 0, 0, 1, 0, 0];
          _tlm = [1, 0, 0, 1, 0, 0];
        case 'Tf':
          if (ops.length >= 2) {
            final name = ops[ops.length - 2];
            gs.fs = _n(ops, ops.length - 1);
            if (name is PdfName) gs.font = _lookupFont(resources, name.value);
          }
        case 'Tc':
          gs.tc = _n(ops, 0);
        case 'Tw':
          gs.tw = _n(ops, 0);
        case 'Tz':
          gs.th = _n(ops, 0) / 100;
        case 'TL':
          gs.tl = _n(ops, 0);
        case 'Ts':
          gs.rise = _n(ops, 0);
        case 'Td':
          _td(_n(ops, 0), _n(ops, 1));
        case 'TD':
          gs.tl = -_n(ops, 1);
          _td(_n(ops, 0), _n(ops, 1));
        case 'Tm':
          if (ops.length >= 6) {
            _tm = [
              _n(ops, 0),
              _n(ops, 1),
              _n(ops, 2),
              _n(ops, 3),
              _n(ops, 4),
              _n(ops, 5),
            ];
            _tlm = List.of(_tm);
          }
        case 'T*':
          _td(0, -gs.tl);
        case 'Tj':
          if (ops.isNotEmpty && ops.last is PdfString) {
            _show(gs, (ops.last as PdfString).bytes);
          }
        case "'":
          _td(0, -gs.tl);
          if (ops.isNotEmpty && ops.last is PdfString) {
            _show(gs, (ops.last as PdfString).bytes);
          }
        case '"':
          if (ops.length >= 3) {
            gs.tw = _n(ops, 0);
            gs.tc = _n(ops, 1);
          }
          _td(0, -gs.tl);
          if (ops.isNotEmpty && ops.last is PdfString) {
            _show(gs, (ops.last as PdfString).bytes);
          }
        case 'TJ':
          if (ops.isNotEmpty && ops.last is PdfArray) {
            for (final e in (ops.last as PdfArray).items) {
              if (e is PdfString) {
                _show(gs, e.bytes);
              } else if (e is PdfNum) {
                final v = e.doubleValue;
                if (!v.isFinite) continue;
                final f = gs.font;
                if (f != null && f.vertical) {
                  _tm = _mul([1, 0, 0, 1, 0, -v / 1000 * gs.fs], _tm);
                } else {
                  _tm = _mul([1, 0, 0, 1, -v / 1000 * gs.fs * gs.th, 0], _tm);
                }
              }
            }
          }
        case 'gs':
          if (ops.isNotEmpty && ops.last is PdfName) {
            _extGState(resources, (ops.last as PdfName).value, gs);
          }
        case 'Do':
          if (ops.isNotEmpty && ops.last is PdfName) {
            _doForm(resources, (ops.last as PdfName).value, gs, depth);
          }
        case 'BI':
          _skipInlineImage(lexer, parser);
      }
      ops.clear();
    }
  }

  void _td(double tx, double ty) {
    _tlm = _mul([1, 0, 0, 1, tx, ty], _tlm);
    _tm = List.of(_tlm);
  }

  PdfFont _lookupFont(PdfDict? res, String name) {
    final fd = res == null ? null : file.dictOf(res['Font']);
    final entry = fd?[name];
    if (entry == null) return fonts.fallback(file);
    return fonts.forDict(file, entry);
  }

  void _extGState(PdfDict? res, String name, _GState gs) {
    final egs = res == null ? null : file.dictOf(res['ExtGState']);
    final d = egs == null ? null : file.dictOf(egs[name]);
    if (d == null) return;
    final f = file.arrayOf(d['Font']);
    if (f != null && f.items.length >= 2) {
      gs.font = fonts.forDict(file, f.items[0]);
      gs.fs = file.numOf(f.items[1])?.toDouble() ?? gs.fs;
    }
  }

  void _doForm(PdfDict? res, String name, _GState gs, int depth) {
    if (depth >= limits.maxFormDepth) return;
    final xo = res == null ? null : file.dictOf(res['XObject']);
    final entry = xo?[name];
    final s = file.resolve(entry);
    if (s is! PdfStream) return;
    if (file.nameOf(s.dict['Subtype']) != 'Form') return;
    final num = entry is PdfRef ? entry.num : s.objNum;
    if (num != 0 && !_activeForms.add(num)) return;
    try {
      final m = file.arrayOf(s.dict['Matrix']);
      var ctm = List.of(gs.ctm);
      if (m != null && m.items.length >= 6) {
        ctm = _mul([
          for (var i = 0; i < 6; i++) file.numOf(m.items[i])?.toDouble() ?? 0,
        ], ctm);
      }
      final inner = gs.copy()..ctm = ctm;
      final savedTm = _tm, savedTlm = _tlm;
      final data = file.streamData(s);
      _exec(data, file.dictOf(s.dict['Resources']) ?? res, inner, depth + 1);
      _tm = savedTm;
      _tlm = savedTlm;
    } finally {
      if (num != 0) _activeForms.remove(num);
    }
  }

  void _skipInlineImage(Lexer lexer, PdfParser parser) {
    // Dictionary up to ID.
    var guard = 0;
    while (guard++ < 4096) {
      final t = lexer.next();
      if (t == Tok.eof) return;
      if (t == Tok.keyword && lexer.strValue == 'ID') break;
    }
    final data = lexer.data;
    var p = lexer.pos;
    if (p < lexer.end && isPdfWhite(data[p])) p++;
    // Find "EI" surrounded by white space / end.
    while (p + 1 < lexer.end) {
      if (data[p] == 0x45 &&
          data[p + 1] == 0x49 &&
          (p == 0 || isPdfWhite(data[p - 1])) &&
          (p + 2 >= lexer.end || isPdfWhite(data[p + 2]))) {
        // Plausibility: the following bytes should look like operators.
        var ok = true;
        for (var k = p + 2; k < math.min(lexer.end, p + 12); k++) {
          final c = data[k];
          if (c > 0x7E || (c < 0x20 && !isPdfWhite(c))) {
            ok = false;
            break;
          }
        }
        if (ok) {
          lexer.pos = p + 2;
          return;
        }
      }
      p++;
    }
    lexer.pos = lexer.end;
  }

  void _show(_GState gs, Uint8List bytes) {
    final font = gs.font ?? fonts.fallback(file);
    final fs = gs.fs;
    final cp = _mul(gs.ctm, _pageMatrix);
    var tmCp = _mul(_tm, cp);
    final asc = font.ascent;
    final desc = font.descent;
    for (final g in font.decode(bytes)) {
      final a = tmCp[0], b = tmCp[1], c = tmCp[2], d = tmCp[3];
      final e = tmCp[4], f = tmCp[5];
      // M = [fs*th 0 0 fs 0 rise] x tmCp
      final ma = fs * gs.th * a, mb = fs * gs.th * b;
      final mc = fs * c, md = fs * d;
      final me = gs.rise * c + e, mf = gs.rise * d + f;
      final w = g.width;
      double x0, x1, y0, y1;
      double ex, ey;
      if (font.vertical) {
        x0 = -w / 2;
        x1 = w / 2;
        y1 = 0;
        y0 = g.vAdvance;
        ex = mc * g.vAdvance + me;
        ey = md * g.vAdvance + mf;
      } else {
        final ink = g.ink;
        x0 = ink != null && ink.useX ? ink.x0! : 0;
        x1 = ink != null && ink.useX ? ink.x1! : w;
        if (ink != null && !ink.useX && ink.x0 != null) {
          x0 = ink.x0! * _inkBlend;
          x1 = w + (ink.x1! - w) * _inkBlend;
        }
        y0 = ink?.y0 ?? desc;
        y1 = ink?.y1 ?? asc;
        ex = ma * w + me;
        ey = mb * w + mf;
      }
      double minX = double.infinity, minY = double.infinity;
      double maxX = -double.infinity, maxY = -double.infinity;
      for (final (gx, gy) in [(x0, y0), (x1, y0), (x0, y1), (x1, y1)]) {
        final px = ma * gx + mc * gy + me;
        final py = mb * gx + md * gy + mf;
        if (px < minX) minX = px;
        if (px > maxX) maxX = px;
        if (py < minY) minY = py;
        if (py > maxY) maxY = py;
      }
      var dx = ex - me, dy = ey - mf;
      final len = math.sqrt(dx * dx + dy * dy);
      final size = math.sqrt(mc * mc + md * md);
      if (len > 1e-9) {
        dx /= len;
        dy /= len;
      } else {
        final l2 = math.sqrt(ma * ma + mb * mb);
        if (l2 > 1e-9) {
          dx = ma / l2;
          dy = mb / l2;
        } else {
          dx = 1;
          dy = 0;
        }
      }
      final onPage =
          maxX >= 0 && minX <= page.width && maxY >= 0 && minY <= page.height;
      if (onPage &&
          minX.isFinite &&
          maxX.isFinite &&
          minY.isFinite &&
          maxY.isFinite) {
        glyphs.add(
          TextGlyph(
            text: g.text,
            ox: me,
            oy: mf,
            ex: ex,
            ey: ey,
            l: minX,
            t: minY,
            r: maxX,
            b: maxY,
            size: size,
            dx: dx,
            dy: dy,
            isSpace: g.isSpace,
          ),
        );
      }
      // Advance the text matrix (text space translation).
      double tx = 0, ty = 0;
      if (font.vertical) {
        ty = g.vAdvance * fs + gs.tc + (g.isSpace ? gs.tw : 0);
      } else {
        tx = (w * fs + gs.tc + (g.isSpace ? gs.tw : 0)) * gs.th;
      }
      _tm = _mul([1, 0, 0, 1, tx, ty], _tm);
      tmCp = [a, b, c, d, tx * a + ty * c + e, tx * b + ty * d + f];
    }
  }
}
