import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, TextDirection;

import '../../../../api/text.dart';
import 'interpreter.dart';
import 'normalize.dart';

const double _spaceThreshold = 0.2; // of the font size
const double _fragmentGap = 2.0; // of the font size

bool _isRtlCode(int c) =>
    (c >= 0x0590 && c <= 0x08FF) ||
    (c >= 0xFB1D && c <= 0xFDFF) ||
    (c >= 0xFE70 && c <= 0xFEFF);

final class _Item {
  _Item(
    this.text,
    this.l,
    this.t,
    this.r,
    this.b,
    this.g, {
    this.synthetic = false,
  });
  final String text;
  double l, t, r, b;
  final TextGlyph? g;
  final bool synthetic;
}

final class _Frag {
  final List<_Item> items = [];
  bool leftward = false;
  TextGlyph? first;
}

final class _Line {
  final List<_Frag> frags = [];
  TextGlyph? first;
  TextGlyph? last;
}

/// Groups glyphs (in content-stream order) into lines and fragments and
/// builds a [PartText].
PartText layoutText(int partIndex, List<TextGlyph> glyphs) {
  if (glyphs.isEmpty) return PartText.empty(partIndex);
  final lines = <_Line>[];
  _Line? line;
  _Frag? frag;
  TextGlyph? prev;
  for (final g in glyphs) {
    final text = _clean(g.text);
    if (text.isEmpty) continue;
    final item = _Item(normalizeGlyphText(text), g.l, g.t, g.r, g.b, g);
    if (prev == null || line == null || frag == null) {
      line = _Line()..first = g;
      lines.add(line);
      frag = _Frag()..first = g;
      line.frags.add(frag);
      frag.items.add(item);
      prev = g;
      line.last = g;
      continue;
    }
    final p = prev;
    final rel = _relate(p, g);
    switch (rel.kind) {
      case _Kind.join:
        frag.items.add(item);
      case _Kind.joinSpace:
        if (!p.isSpace &&
            !g.isSpace &&
            !_isWhite(text) &&
            !_isWhite(frag.items.last.text)) {
          frag.items.add(_spaceBetween(frag.items.last, item, g));
        }
        frag.items.add(item);
      case _Kind.leftward:
        frag.leftward = true;
        frag.items.add(item);
      case _Kind.newFragment:
        frag = _Frag()..first = g;
        line.frags.add(frag);
        frag.items.add(item);
      case _Kind.newLine:
        line = _Line()..first = g;
        lines.add(line);
        frag = _Frag()..first = g;
        line.frags.add(frag);
        frag.items.add(item);
    }
    prev = g;
    line.last = g;
  }
  return _build(partIndex, lines);
}

String _clean(String t) {
  var needs = false;
  for (var i = 0; i < t.length; i++) {
    if (t.codeUnitAt(i) < 0x20) {
      needs = true;
      break;
    }
  }
  if (!needs) return t;
  final sb = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    final c = t.codeUnitAt(i);
    if (c >= 0x20) sb.writeCharCode(c);
  }
  return sb.toString();
}

bool _isWhite(String t) {
  for (var i = 0; i < t.length; i++) {
    final c = t.codeUnitAt(i);
    if (c != 0x20 && c != 0xA0 && c != 0x09) return false;
  }
  return true;
}

enum _Kind { join, joinSpace, leftward, newFragment, newLine }

final class _Rel {
  const _Rel(this.kind);
  final _Kind kind;
}

_Rel _relate(TextGlyph p, TextGlyph g) {
  const none = _Rel(_Kind.newLine);
  final dot = p.dx * g.dx + p.dy * g.dy;
  if (dot < 0.98) return none;
  final big = math.max(p.size, g.size);
  final small = math.min(p.size, g.size);
  if (small <= 0 || big / small > 3) {
    return none;
  }
  final vx = g.ox - p.ox, vy = g.oy - p.oy;
  final along = vx * p.dx + vy * p.dy;
  final perp = -vx * p.dy + vy * p.dx;
  if (perp.abs() > 0.5 * big) return none;
  final pLen = (p.ex - p.ox) * p.dx + (p.ey - p.oy) * p.dy;
  final gap = along - pLen;
  final size = big;
  if (gap >= -0.5 * size) {
    if (gap < _spaceThreshold * size) return const _Rel(_Kind.join);
    if (gap < _fragmentGap * size) return const _Rel(_Kind.joinSpace);
    return const _Rel(_Kind.newFragment);
  }
  // Leftward flow (right-to-left text emitted in logical order): the new
  // glyph ends where the previous one starts.
  final gLen = (g.ex - g.ox) * p.dx + (g.ey - g.oy) * p.dy;
  final gapR = -along - gLen;
  if (gapR >= -0.5 * size && gapR < _fragmentGap * size && _hasRtl(g.text)) {
    return const _Rel(_Kind.leftward);
  }
  return none;
}

bool _hasRtl(String t) {
  for (final r in t.runes) {
    if (_isRtlCode(r)) return true;
  }
  return false;
}

_Item _spaceBetween(_Item a, _Item b, TextGlyph g) {
  final horizontal = g.dx.abs() >= g.dy.abs();
  if (horizontal) {
    final l = math.min(a.r, b.l);
    final r = math.max(a.r, b.l);
    return _Item(
      ' ',
      l,
      math.min(a.t, b.t),
      r,
      math.max(a.b, b.b),
      null,
      synthetic: true,
    );
  }
  final t = math.min(a.b, b.t);
  final bt = math.max(a.b, b.t);
  return _Item(
    ' ',
    math.min(a.l, b.l),
    t,
    math.max(a.r, b.r),
    bt,
    null,
    synthetic: true,
  );
}

PartText _build(int partIndex, List<_Line> lines) {
  final sb = StringBuffer();
  final fragments = <TextFragment>[];
  var paragraph = 0;
  _Line? prevLine;
  var length = 0;
  for (var li = 0; li < lines.length; li++) {
    final line = lines[li];
    if (li > 0) {
      sb.write('\n');
      length += 1;
    }
    if (prevLine != null && _newParagraph(prevLine, line)) paragraph++;
    prevLine = line;
    var firstFrag = true;
    for (final frag in line.frags) {
      if (!firstFrag) {
        sb.write(' ');
        length += 1;
      }
      firstFrag = false;
      var items = frag.items;
      var rtl = frag.leftward;
      if (!rtl && _rtlDominant(items)) {
        items = _visualToLogical(items);
        rtl = true;
      }
      final start = length;
      final boxes = <double>[];
      double l = double.infinity, t = double.infinity;
      double r = -double.infinity, b = -double.infinity;
      for (final it in items) {
        final n = it.text.length;
        sb.write(it.text);
        length += n;
        if (it.l < l) l = it.l;
        if (it.t < t) t = it.t;
        if (it.r > r) r = it.r;
        if (it.b > b) b = it.b;
        final horizontal = it.g == null
            ? true
            : it.g!.dx.abs() >= it.g!.dy.abs();
        for (var k = 0; k < n; k++) {
          if (n == 1) {
            boxes.addAll([it.l, it.t, it.r, it.b]);
          } else if (horizontal) {
            final w = (it.r - it.l) / n;
            final flip = it.g != null && it.g!.dx < 0;
            final idx = flip ? n - 1 - k : k;
            boxes.addAll([it.l + idx * w, it.t, it.l + (idx + 1) * w, it.b]);
          } else {
            final h = (it.b - it.t) / n;
            final flip = it.g != null && it.g!.dy < 0;
            final idx = flip ? n - 1 - k : k;
            boxes.addAll([it.l, it.t + idx * h, it.r, it.t + (idx + 1) * h]);
          }
        }
      }
      if (length == start) continue;
      fragments.add(
        TextFragment(
          start: start,
          end: length,
          bounds: Rect.fromLTRB(l, t, r, b),
          charBoxes: Float32List.fromList(boxes),
          direction: rtl ? TextDirection.rtl : TextDirection.ltr,
          paragraph: paragraph,
        ),
      );
    }
  }
  return PartText(
    partIndex: partIndex,
    text: sb.toString(),
    fragments: fragments,
  );
}

bool _newParagraph(_Line a, _Line b) {
  final p = a.first!, g = b.first!;
  final dot = p.dx * g.dx + p.dy * g.dy;
  if (dot < 0.98) return true;
  final vx = g.ox - p.ox, vy = g.oy - p.oy;
  // Perpendicular distance in the direction of reading (down the page).
  final perp = -vx * p.dy + vy * p.dx;
  final size = math.max(p.size, g.size);
  return perp < 0 || perp > 1.8 * size;
}

bool _rtlDominant(List<_Item> items) {
  var rtl = 0, ltr = 0;
  for (final it in items) {
    for (final r in it.text.runes) {
      if (_isRtlCode(r)) {
        rtl++;
      } else if ((r >= 0x41 && r <= 0x5A) ||
          (r >= 0x61 && r <= 0x7A) ||
          r > 0x2FF) {
        ltr++;
      }
    }
  }
  return rtl > 0 && rtl >= ltr;
}

/// Reverses a visually ordered run into logical order, keeping digit
/// sequences and embedded Latin words in reading order.
List<_Item> _visualToLogical(List<_Item> items) {
  final out = items.reversed.toList();
  var i = 0;
  while (i < out.length) {
    if (_isLtrItem(out[i])) {
      var j = i;
      while (j < out.length && _isLtrItem(out[j])) {
        j++;
      }
      final seg = out.sublist(i, j).reversed.toList();
      out.setRange(i, j, seg);
      i = j;
    } else {
      i++;
    }
  }
  return out;
}

bool _isLtrItem(_Item it) {
  final r = it.text.runes.first;
  return (r >= 0x30 && r <= 0x39) ||
      (r >= 0x41 && r <= 0x5A) ||
      (r >= 0x61 && r <= 0x7A);
}
