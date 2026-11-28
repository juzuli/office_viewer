import 'dart:typed_data';

import 'fib.dart';

/// A half-open CP range of a story in the document text.
class CpRange {
  const CpRange(this.start, this.end);

  final int start;
  final int end;

  int get length => end - start;
  bool get isEmpty => end <= start;
}

/// The six header/footer stories of one section ([MS-DOC] 2.4.5): even and
/// odd (default) headers and footers, and the first-page header and footer.
/// A range is null when the section has no such story.
class SectionHeaders {
  const SectionHeaders({
    this.evenHeader,
    this.defaultHeader,
    this.evenFooter,
    this.defaultFooter,
    this.firstHeader,
    this.firstFooter,
  });

  final CpRange? evenHeader;
  final CpRange? defaultHeader;
  final CpRange? evenFooter;
  final CpRange? defaultFooter;
  final CpRange? firstHeader;
  final CpRange? firstFooter;
}

/// `PlcfHdd` ([MS-DOC] 2.8.? / 2.4.5): story boundaries inside the header
/// sub-document. The first six stories are the footnote/endnote separators;
/// every section then owns six (even header, default header, even footer,
/// default footer, first header, first footer).
class HeaderStories {
  HeaderStories(this.sections);

  const HeaderStories.empty() : sections = const [];

  /// Per section (index = section number), absolute CP ranges.
  final List<SectionHeaders> sections;

  static HeaderStories parse(
    Uint8List table,
    FcLcb loc, {
    required int headerStart,
    required int ccpHdd,
    required int sectionCount,
  }) {
    if (loc.lcb < 8 || loc.fc + loc.lcb > table.length || ccpHdd == 0) {
      return const HeaderStories.empty();
    }
    final d = ByteData.sublistView(table);
    final count = loc.lcb ~/ 4;
    final cps = <int>[
      for (var i = 0; i < count; i++)
        d.getUint32(loc.fc + i * 4, Endian.little),
    ];
    CpRange? story(int i) {
      if (i + 1 >= cps.length) return null;
      var a = cps[i], b = cps[i + 1];
      if (b < a) return null;
      if (a > ccpHdd) return null;
      if (b > ccpHdd) b = ccpHdd;
      return CpRange(headerStart + a, headerStart + b);
    }

    final out = <SectionHeaders>[];
    for (var s = 0; s < sectionCount; s++) {
      final base = 6 + s * 6;
      out.add(
        SectionHeaders(
          evenHeader: story(base),
          defaultHeader: story(base + 1),
          evenFooter: story(base + 2),
          defaultFooter: story(base + 3),
          firstHeader: story(base + 4),
          firstFooter: story(base + 5),
        ),
      );
    }
    return HeaderStories(out);
  }
}
