import 'dart:typed_data';

import 'fib.dart';

/// Formatted disk pages ([MS-DOC] 2.9.84 `ChpxFkp`, 2.9.171 `PapxFkp`) read
/// through `PlcBteChpx` / `PlcBtePapx`.
///
/// An FKP is addressed by **file offset** (`fc`) in the `WordDocument` stream,
/// not by CP; [FcRuns] keeps the runs sorted by `fc` so a character's
/// properties are found by mapping its CP to an `fc` through the piece table
/// and binary searching here.
class FcRuns {
  FcRuns._(
    this._starts,
    this._ends,
    this._istd,
    this._from,
    this._to,
    this.buffer,
  );

  /// An empty run list.
  factory FcRuns.empty() =>
      FcRuns._(const [], const [], const [], const [], const [], Uint8List(0));

  final List<int> _starts;
  final List<int> _ends;
  final List<int> _istd;
  final List<int> _from;
  final List<int> _to;

  /// The `WordDocument` stream the property bytes are read from.
  final Uint8List buffer;

  int get length => _starts.length;

  /// Index of the run that holds [fc], or -1.
  int indexOf(int fc) {
    var lo = 0, hi = _starts.length - 1, best = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_starts[mid] <= fc) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (best >= 0 && fc < _ends[best]) return best;
    return -1;
  }

  /// The smallest run start greater than [fc], or null.
  int? nextStartAfter(int fc) {
    var lo = 0, hi = _starts.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_starts[mid] <= fc) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < _starts.length ? _starts[lo] : null;
  }

  int startOf(int i) => _starts[i];
  int endOf(int i) => _ends[i];

  /// Style index of a `PAPX` run (0 for `CHPX` runs).
  int istdOf(int i) => _istd[i];

  /// Start of the run's `grpprl` bytes in [buffer].
  int grpStart(int i) => _from[i];

  /// End (exclusive) of the run's `grpprl` bytes.
  int grpEnd(int i) => _to[i];

  /// Reads the `CHPX` runs listed by the `PlcfBteChpx` at [plc] in [table].
  static FcRuns readChpx(
    Uint8List word,
    Uint8List table,
    FcLcb plc, {
    void Function(String)? warn,
  }) => _read(word, table, plc, papx: false, warn: warn);

  /// Reads the `PAPX` runs listed by the `PlcfBtePapx` at [plc] in [table].
  static FcRuns readPapx(
    Uint8List word,
    Uint8List table,
    FcLcb plc, {
    void Function(String)? warn,
  }) => _read(word, table, plc, papx: true, warn: warn);

  static FcRuns _read(
    Uint8List word,
    Uint8List table,
    FcLcb plc, {
    required bool papx,
    void Function(String)? warn,
  }) {
    if (plc.lcb < 12 || plc.fc + plc.lcb > table.length) {
      if (plc.lcb != 0) warn?.call('Property bin table lies outside the file.');
      return FcRuns.empty();
    }
    final td = ByteData.sublistView(table);
    final n = (plc.lcb - 4) ~/ 8;
    final pnBase = plc.fc + (n + 1) * 4;
    final entries = <_Run>[];
    var badPages = 0;
    for (var i = 0; i < n; i++) {
      final pn = td.getUint32(pnBase + i * 4, Endian.little) & 0x3FFFFF;
      final page = pn * 512;
      if (page + 512 > word.length) {
        badPages++;
        continue;
      }
      if (papx) {
        _papxPage(word, page, entries);
      } else {
        _chpxPage(word, page, entries);
      }
    }
    if (badPages > 0) {
      warn?.call('$badPages formatting page(s) lie outside the file.');
    }
    entries.sort((a, b) => a.start.compareTo(b.start));
    return FcRuns._(
      [for (final e in entries) e.start],
      [for (final e in entries) e.end],
      [for (final e in entries) e.istd],
      [for (final e in entries) e.from],
      [for (final e in entries) e.to],
      word,
    );
  }

  static void _chpxPage(Uint8List w, int page, List<_Run> out) {
    final d = ByteData.sublistView(w);
    final crun = w[page + 511];
    if (crun == 0 || 4 * (crun + 1) + crun > 511) return;
    final rgb = page + 4 * (crun + 1);
    for (var i = 0; i < crun; i++) {
      final start = d.getUint32(page + i * 4, Endian.little);
      final end = d.getUint32(page + (i + 1) * 4, Endian.little);
      if (end <= start) continue;
      final b = w[rgb + i];
      if (b == 0) continue;
      final at = page + b * 2;
      if (at >= page + 511) continue;
      final cb = w[at];
      if (at + 1 + cb > page + 512) continue;
      out.add(_Run(start, end, 0, at + 1, at + 1 + cb));
    }
  }

  static void _papxPage(Uint8List w, int page, List<_Run> out) {
    final d = ByteData.sublistView(w);
    final cpara = w[page + 511];
    if (cpara == 0 || 4 * (cpara + 1) + 13 * cpara > 511) return;
    final bx = page + 4 * (cpara + 1);
    for (var i = 0; i < cpara; i++) {
      final start = d.getUint32(page + i * 4, Endian.little);
      final end = d.getUint32(page + (i + 1) * 4, Endian.little);
      if (end <= start) continue;
      final b = w[bx + i * 13];
      if (b == 0) continue;
      final at = page + b * 2;
      if (at >= page + 511) continue;
      var cb = w[at];
      int from, size;
      if (cb == 0) {
        cb = w[at + 1];
        from = at + 2;
        size = cb * 2;
      } else {
        from = at + 1;
        size = cb * 2 - 1;
      }
      if (size < 2 || from + size > page + 512) continue;
      final istd = w[from] | (w[from + 1] << 8);
      out.add(_Run(start, end, istd, from + 2, from + size));
    }
  }
}

class _Run {
  _Run(this.start, this.end, this.istd, this.from, this.to);

  final int start;
  final int end;
  final int istd;
  final int from;
  final int to;
}
