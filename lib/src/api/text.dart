import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// A run of text that occupies one box on the part, such as a line fragment
/// of a PDF or a spreadsheet cell.
final class TextFragment {
  const TextFragment({
    required this.start,
    required this.end,
    required this.bounds,
    this.charBoxes,
    this.direction = TextDirection.ltr,
    this.paragraph = 0,
  }) : assert(start <= end);

  /// Range in `PartText.text` (UTF-16 code units), end exclusive.
  final int start;
  final int end;

  /// Bounding box in part points.
  final Rect bounds;

  /// Optional per-code-unit boxes: `left, top, right, bottom` for each unit
  /// in `start..end`, so `charBoxes.length == (end - start) * 4`. When null,
  /// positions are interpolated across [bounds].
  final Float32List? charBoxes;

  final TextDirection direction;

  /// Fragments with the same paragraph id belong to one paragraph.
  final int paragraph;

  int get length => end - start;

  /// The box of the code unit at text offset [offset] (within `start..end`).
  Rect boxAt(int offset) {
    assert(offset >= start && offset < end);
    final i = offset - start;
    final boxes = charBoxes;
    if (boxes != null && boxes.length >= (i + 1) * 4) {
      return Rect.fromLTRB(
        boxes[i * 4],
        boxes[i * 4 + 1],
        boxes[i * 4 + 2],
        boxes[i * 4 + 3],
      );
    }
    final n = math.max(1, length);
    final w = bounds.width / n;
    final left = direction == TextDirection.rtl
        ? bounds.right - (i + 1) * w
        : bounds.left + i * w;
    return Rect.fromLTWH(left, bounds.top, w, bounds.height);
  }
}

/// The text of one part with the geometry needed to highlight and select it.
final class PartText {
  const PartText({
    required this.partIndex,
    required this.text,
    this.fragments = const [],
  });

  /// An empty result, for parts without text (a scanned PDF page).
  const PartText.empty(this.partIndex) : text = '', fragments = const [];

  final int partIndex;

  /// The extracted text in reading order. Paragraphs are separated by `\n`.
  final String text;

  /// Boxes for [text], ordered by `start`. They may leave gaps (for example
  /// the newline characters between fragments).
  final List<TextFragment> fragments;

  /// Rectangles (part points) covering `start..end`, one per fragment touched,
  /// merged across contiguous characters of a fragment.
  List<Rect> rectsForRange(int start, int end) {
    if (end <= start) return const [];
    final out = <Rect>[];
    for (final f in fragments) {
      if (f.end <= start) continue;
      if (f.start >= end) break;
      final s = math.max(start, f.start);
      final e = math.min(end, f.end);
      if (e <= s) continue;
      if (s == f.start && e == f.end) {
        out.add(f.bounds);
        continue;
      }
      Rect? box;
      for (var o = s; o < e; o++) {
        final b = f.boxAt(o);
        box = box == null ? b : box.expandToInclude(b);
      }
      if (box != null) out.add(box);
    }
    return out;
  }

  /// The text offset under [point] (part points), or null when no fragment
  /// is there. With [nearest] the closest fragment wins instead of null.
  int? offsetAt(Offset point, {bool nearest = false}) {
    TextFragment? best;
    var bestDistance = double.infinity;
    for (final f in fragments) {
      if (f.length == 0) continue;
      final d = _distanceToRect(f.bounds, point);
      if (d < bestDistance) {
        bestDistance = d;
        best = f;
        if (d == 0) break;
      }
    }
    if (best == null) return null;
    if (bestDistance > 0 && !nearest) return null;
    // Find the code unit whose box is horizontally closest to the point.
    var bestOffset = best.start;
    var bestUnit = double.infinity;
    for (var o = best.start; o < best.end; o++) {
      final b = best.boxAt(o);
      final dx = point.dx < b.left
          ? b.left - point.dx
          : (point.dx > b.right ? point.dx - b.right : 0.0);
      if (dx < bestUnit) {
        bestUnit = dx;
        bestOffset = o;
        if (dx == 0) break;
      }
    }
    return bestOffset;
  }

  /// The word containing [offset]: a run of letters/digits/underscore, or a
  /// run of whitespace, or a single other character.
  TextRange wordAt(int offset) {
    if (text.isEmpty) return const TextRange.collapsed(0);
    final o = offset.clamp(0, text.length - 1);
    final kind = _kind(text.codeUnitAt(o));
    if (kind == _CharKind.other) return TextRange(start: o, end: o + 1);
    var s = o;
    var e = o + 1;
    while (s > 0 && _kind(text.codeUnitAt(s - 1)) == kind) {
      s--;
    }
    while (e < text.length && _kind(text.codeUnitAt(e)) == kind) {
      e++;
    }
    return TextRange(start: s, end: e);
  }

  /// The paragraph containing [offset]: the union of fragments sharing its
  /// paragraph id, or the surrounding `\n`-delimited block when no fragment
  /// covers the offset.
  TextRange paragraphAt(int offset) {
    if (text.isEmpty) return const TextRange.collapsed(0);
    final o = offset.clamp(0, text.length);
    TextFragment? hit;
    for (final f in fragments) {
      if (o >= f.start && o < f.end) {
        hit = f;
        break;
      }
    }
    if (hit != null) {
      var s = hit.start;
      var e = hit.end;
      for (final f in fragments) {
        if (f.paragraph == hit.paragraph) {
          s = math.min(s, f.start);
          e = math.max(e, f.end);
        }
      }
      return TextRange(start: s, end: e);
    }
    var s = o;
    var e = o;
    while (s > 0 && text.codeUnitAt(s - 1) != 0x0A) {
      s--;
    }
    while (e < text.length && text.codeUnitAt(e) != 0x0A) {
      e++;
    }
    return TextRange(start: s, end: e);
  }

  static double _distanceToRect(Rect r, Offset p) {
    final dx = p.dx < r.left
        ? r.left - p.dx
        : (p.dx > r.right ? p.dx - r.right : 0.0);
    final dy = p.dy < r.top
        ? r.top - p.dy
        : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
    return math.sqrt(dx * dx + dy * dy);
  }

  static _CharKind _kind(int unit) {
    if (unit == 0x20 ||
        unit == 0x09 ||
        unit == 0x0A ||
        unit == 0x0D ||
        unit == 0xA0) {
      return _CharKind.space;
    }
    final isWord =
        (unit >= 0x30 && unit <= 0x39) ||
        (unit >= 0x41 && unit <= 0x5A) ||
        (unit >= 0x61 && unit <= 0x7A) ||
        unit == 0x5F ||
        unit > 0x7F;
    return isWord ? _CharKind.word : _CharKind.other;
  }
}

enum _CharKind { word, space, other }
