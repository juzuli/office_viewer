import '../file.dart';
import '../objects.dart';
import 'names.dart';

final class _LabelRange {
  _LabelRange(this.start, this.style, this.prefix, this.firstNumber);
  final int start;
  final String? style;
  final String prefix;
  final int firstNumber;
}

/// Page labels from the catalog's `/PageLabels` number tree.
final class PageLabels {
  PageLabels._(this._ranges);

  final List<_LabelRange> _ranges;

  static PageLabels read(PdfFile file) {
    final root = file.catalog['PageLabels'];
    final ranges = <_LabelRange>[];
    if (root != null) {
      for (final e in readNumberTree(file, root)) {
        final d = file.dictOf(e.value);
        if (d == null) continue;
        ranges.add(
          _LabelRange(
            e.key,
            file.nameOf(d['S']),
            file.textOf(d['P']) ?? '',
            (file.numOf(d['St']) ?? 1).toInt(),
          ),
        );
      }
      ranges.sort((a, b) => a.start.compareTo(b.start));
    }
    return PageLabels._(ranges);
  }

  bool get isEmpty => _ranges.isEmpty;

  /// The label of zero-based page [index]; the 1-based number as a string
  /// when the document defines no labels.
  String labelFor(int index) {
    if (_ranges.isEmpty) return '${index + 1}';
    _LabelRange? r;
    for (final c in _ranges) {
      if (c.start <= index) {
        r = c;
      } else {
        break;
      }
    }
    if (r == null) return '${index + 1}';
    final n = r.firstNumber + (index - r.start);
    switch (r.style) {
      case 'D':
        return '${r.prefix}$n';
      case 'R':
        return '${r.prefix}${_roman(n).toUpperCase()}';
      case 'r':
        return '${r.prefix}${_roman(n)}';
      case 'A':
        return '${r.prefix}${_alpha(n).toUpperCase()}';
      case 'a':
        return '${r.prefix}${_alpha(n)}';
      default:
        return r.prefix;
    }
  }
}

String _roman(int n) {
  if (n <= 0 || n >= 4000) return '$n';
  const vals = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1];
  const syms = [
    'm', 'cm', 'd', 'cd', 'c', 'xc', 'l', 'xl', 'x', 'ix', 'v', 'iv', 'i', //
  ];
  final sb = StringBuffer();
  for (var i = 0; i < vals.length; i++) {
    while (n >= vals[i]) {
      sb.write(syms[i]);
      n -= vals[i];
    }
  }
  return sb.toString();
}

/// A, B, ..., Z, AA, BB, ..., ZZ, AAA, ... (ISO 32000-1 12.4.2).
String _alpha(int n) {
  if (n <= 0) return '$n';
  final letter = String.fromCharCode(0x61 + (n - 1) % 26);
  final count = (n - 1) ~/ 26 + 1;
  return letter * count;
}
