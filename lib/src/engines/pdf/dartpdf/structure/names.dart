import 'dart:ui' show Offset;

import '../../../../api/links.dart';
import '../file.dart';
import '../objects.dart';
import 'page_tree.dart';

/// Reads a number tree (`/Nums` leaves, `/Kids` inner nodes) iteratively.
List<MapEntry<int, PdfObject>> readNumberTree(PdfFile file, PdfObject root) {
  final out = <MapEntry<int, PdfObject>>[];
  final stack = <PdfObject?>[root];
  final seen = <Object>{};
  var steps = 0;
  while (stack.isNotEmpty && steps++ < 200000) {
    final o = stack.removeLast();
    if (o is PdfRef && !seen.add(o.num)) continue;
    final d = file.dictOf(o);
    if (d == null) continue;
    final nums = file.arrayOf(d['Nums']);
    if (nums != null) {
      for (var i = 0; i + 1 < nums.items.length; i += 2) {
        final k = file.numOf(nums.items[i]);
        if (k != null) out.add(MapEntry(k.toInt(), nums.items[i + 1]));
      }
    }
    final kids = file.arrayOf(d['Kids']);
    if (kids != null) {
      for (var i = kids.items.length - 1; i >= 0; i--) {
        stack.add(kids.items[i]);
      }
    }
  }
  return out;
}

/// Reads a name tree (`/Names` leaves) into a map keyed by the raw string.
Map<String, PdfObject> readNameTree(PdfFile file, PdfObject root) {
  final out = <String, PdfObject>{};
  final stack = <PdfObject?>[root];
  final seen = <Object>{};
  var steps = 0;
  while (stack.isNotEmpty && steps++ < 200000) {
    final o = stack.removeLast();
    if (o is PdfRef && !seen.add(o.num)) continue;
    final d = file.dictOf(o);
    if (d == null) continue;
    final names = file.arrayOf(d['Names']);
    if (names != null) {
      for (var i = 0; i + 1 < names.items.length; i += 2) {
        final k = file.resolve(names.items[i]);
        if (k is PdfString) {
          out.putIfAbsent(_key(k.bytes), () => names.items[i + 1]);
        }
      }
    }
    final kids = file.arrayOf(d['Kids']);
    if (kids != null) {
      for (var i = kids.items.length - 1; i >= 0; i--) {
        stack.add(kids.items[i]);
      }
    }
  }
  return out;
}

String _key(List<int> b) => String.fromCharCodes(b);

/// Resolves destinations (explicit arrays, named destinations) and actions
/// to [LinkTarget]s in part coordinates.
final class Destinations {
  Destinations(this.file, this.pages) {
    for (final p in pages) {
      if (p.objNum != 0) _pageByObj[p.objNum] = p.index;
    }
  }

  final PdfFile file;
  final List<PdfPage> pages;
  final Map<int, int> _pageByObj = {};
  Map<String, PdfObject>? _names;
  PdfDict? _legacyDests;

  Map<String, PdfObject> get _nameMap {
    var m = _names;
    if (m == null) {
      m = {};
      final names = file.dictOf(file.catalog['Names']);
      final dests = names?['Dests'];
      if (dests != null) m = readNameTree(file, dests);
      _names = m;
      _legacyDests = file.dictOf(file.catalog['Dests']);
    }
    return m;
  }

  /// The destination object registered under [name], or null.
  PdfObject? lookup(String name) {
    final v = _nameMap[name];
    if (v != null) return v;
    return _legacyDests?[name];
  }

  /// Resolves a destination value (array, name, string or `/D` dictionary).
  /// A name that cannot be found yields a [NamedTarget].
  LinkTarget? resolveDest(PdfObject? dest, {int depth = 0}) {
    if (depth > 4) return null;
    final d = file.resolve(dest);
    if (d is PdfArray) return _fromArray(d);
    if (d is PdfDict) return resolveDest(d['D'], depth: depth + 1);
    String? name;
    if (d is PdfName) name = d.value;
    if (d is PdfString) name = _key(d.bytes);
    if (name != null) {
      final v = lookup(name);
      if (v == null) return NamedTarget(name);
      final t = resolveDest(v, depth: depth + 1);
      return t ?? NamedTarget(name);
    }
    return null;
  }

  PartTarget? _fromArray(PdfArray a) {
    if (a.items.isEmpty) return null;
    final first = a.items[0];
    int? index;
    if (first is PdfRef) {
      index = _pageByObj[first.num];
      // Fall back to the page tree's own ordering when the ref is odd.
      index ??= pages
          .where((p) => p.objNum == first.num)
          .map((p) => p.index)
          .firstOrNull;
    } else if (first is PdfNum) {
      // Remote-style page number; accept when in range.
      final n = first.intValue;
      if (n >= 0 && n < pages.length) index = n;
    }
    if (index == null || index >= pages.length) return null;
    final page = pages[index];
    final type = a.items.length > 1 ? file.nameOf(a.items[1]) : null;
    double? v(int i) {
      if (i >= a.items.length) return null;
      final n = file.numOf(a.items[i]);
      return n?.toDouble();
    }

    double? left, top;
    double? zoom;
    switch (type) {
      case 'XYZ':
        left = v(2);
        top = v(3);
        zoom = v(4);
      case 'FitH':
      case 'FitBH':
        top = v(2);
      case 'FitV':
      case 'FitBV':
        left = v(2);
      case 'FitR':
        left = v(2);
        top = v(5);
    }
    Offset? pos;
    if (left != null || top != null) {
      final m = page.toPartMatrix;
      // Missing coordinates keep the page edge of the visible box.
      final x = left ?? page.box[0];
      final y = top ?? page.box[3];
      pos = Offset(m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]);
      if (left == null || top == null) {
        // Only one axis is meaningful: report the origin for the other.
        final ox = left == null ? 0.0 : pos.dx;
        final oy = top == null ? 0.0 : pos.dy;
        pos = Offset(ox, oy);
      }
    }
    return PartTarget(
      index,
      position: pos,
      zoomPercent: zoom != null && zoom > 0 ? zoom * 100 : null,
    );
  }

  /// Resolves an action dictionary (`/GoTo`, `/URI`).
  LinkTarget? resolveAction(PdfObject? action, {int depth = 0}) {
    if (depth > 4) return null;
    final a = file.dictOf(action);
    if (a == null) return null;
    switch (file.nameOf(a['S'])) {
      case 'GoTo':
        return resolveDest(a['D']);
      case 'URI':
        final u = file.resolve(a['URI']);
        if (u is PdfString) {
          final s = String.fromCharCodes(u.bytes).trim();
          if (s.isEmpty) return null;
          try {
            return UriTarget(Uri.parse(s));
          } on FormatException {
            return null;
          }
        }
        return null;
    }
    // Chained actions: use the first resolvable one.
    final next = file.resolve(a['Next']);
    if (next is PdfArray && next.items.isNotEmpty) {
      return resolveAction(next.items.first, depth: depth + 1);
    }
    if (next is PdfDict) return resolveAction(next, depth: depth + 1);
    return null;
  }
}
