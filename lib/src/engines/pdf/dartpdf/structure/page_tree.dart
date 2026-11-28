import '../file.dart';
import '../objects.dart';

/// A page with its inherited attributes resolved.
final class PdfPage {
  PdfPage({
    required this.index,
    required this.objNum,
    required this.dict,
    required this.mediaBox,
    required this.box,
    required this.rotation,
    required this.userUnit,
    required this.resources,
  });

  /// Zero-based position in the document.
  final int index;

  /// Object number of the page dictionary (0 if direct).
  final int objNum;
  final PdfDict dict;

  /// `[x0, y0, x1, y1]`, normalised.
  final List<double> mediaBox;

  /// The visible box: CropBox clipped to MediaBox when present, else MediaBox.
  final List<double> box;

  /// `/Rotate` normalised to 0, 90, 180 or 270.
  final int rotation;

  /// `/UserUnit`: the size of one user-space unit in 1/72 inch (default 1).
  /// Reported for the host; it does NOT scale [width], [height] or
  /// [toPartMatrix], so part geometry matches what the native renderers
  /// (CoreGraphics, `PdfRenderer`, `Windows.Data.Pdf`) draw and what PDFKit
  /// reports.
  final double userUnit;
  final PdfDict? resources;

  /// Page width in points after rotation.
  double get width => rotation % 180 == 0 ? box[2] - box[0] : box[3] - box[1];

  /// Page height in points after rotation.
  double get height => rotation % 180 == 0 ? box[3] - box[1] : box[2] - box[0];

  /// Affine matrix `[a, b, c, d, e, f]` taking default user space to part
  /// points (top-left origin, after rotation): `x' = a x + c y + e`,
  /// `y' = b x + d y + f`.
  List<double> get toPartMatrix {
    const u = 1.0;
    final x0 = box[0], y0 = box[1], x1 = box[2], y1 = box[3];
    switch (rotation) {
      case 90:
        return [0, u, u, 0, -u * y0, -u * x0];
      case 180:
        return [-u, 0, 0, u, u * x1, -u * y0];
      case 270:
        return [0, -u, -u, 0, u * y1, u * x1];
      default:
        return [u, 0, 0, -u, -u * x0, u * y1];
    }
  }
}

const List<double> _letter = [0, 0, 612, 792];

/// Walks the page tree iteratively (no recursion, cycle-safe).
List<PdfPage> readPages(PdfFile file) {
  final pages = <PdfPage>[];
  final root = file.dictOf(file.catalog['Pages']);
  final visited = <Object>{};
  if (root != null) {
    final stack = <_Node>[_Node(file.catalog['Pages'], const _Inherited())];
    while (stack.isNotEmpty && pages.length < file.limits.maxPages) {
      final node = stack.removeLast();
      final ref = node.ref;
      if (ref is PdfRef && !visited.add(ref.num)) continue;
      final d = file.dictOf(ref);
      if (d == null) continue;
      if (ref is PdfDict && !visited.add(d)) continue;
      final inh = node.inherited.overlay(file, d);
      final kids = file.arrayOf(d['Kids']);
      final type = file.nameOf(d['Type']);
      if (kids != null && type != 'Page') {
        // Push in reverse so pages come out in order.
        for (var i = kids.items.length - 1; i >= 0; i--) {
          stack.add(_Node(kids.items[i], inh));
        }
      } else {
        pages.add(
          _makePage(file, pages.length, ref is PdfRef ? ref.num : 0, d, inh),
        );
      }
    }
  }
  if (pages.isEmpty) {
    // Broken tree: fall back to every object that says it is a page.
    final nums = file.objectNumbers.toList()..sort();
    for (final n in nums) {
      final o = file.getObject(n);
      if (o is PdfDict && file.nameOf(o['Type']) == 'Page') {
        pages.add(
          _makePage(
            file,
            pages.length,
            n,
            o,
            const _Inherited().overlay(file, o),
          ),
        );
        if (pages.length >= file.limits.maxPages) break;
      }
    }
  }
  return pages;
}

final class _Node {
  _Node(this.ref, this.inherited);
  final PdfObject? ref;
  final _Inherited inherited;
}

final class _Inherited {
  const _Inherited({
    this.mediaBox,
    this.cropBox,
    this.rotate,
    this.userUnit,
    this.resources,
  });
  final List<double>? mediaBox;
  final List<double>? cropBox;
  final int? rotate;
  final double? userUnit;
  final PdfDict? resources;

  _Inherited overlay(PdfFile f, PdfDict d) {
    final rot = f.numOf(d['Rotate']);
    final uu = f.numOf(d['UserUnit']);
    return _Inherited(
      mediaBox: f.rectOf(d['MediaBox']) ?? mediaBox,
      cropBox: f.rectOf(d['CropBox']) ?? cropBox,
      rotate: rot?.round() ?? rotate,
      userUnit: uu != null && uu > 0 && uu.isFinite ? uu.toDouble() : userUnit,
      resources: f.dictOf(d['Resources']) ?? resources,
    );
  }
}

bool _valid(List<double> r) => r[2] - r[0] > 0 && r[3] - r[1] > 0;

PdfPage _makePage(PdfFile f, int index, int objNum, PdfDict d, _Inherited inh) {
  var media = inh.mediaBox;
  if (media == null || !_valid(media)) media = _letter;
  var box = media;
  final crop = inh.cropBox;
  if (crop != null && _valid(crop)) {
    final x0 = crop[0] > media[0] ? crop[0] : media[0];
    final y0 = crop[1] > media[1] ? crop[1] : media[1];
    final x1 = crop[2] < media[2] ? crop[2] : media[2];
    final y1 = crop[3] < media[3] ? crop[3] : media[3];
    if (x1 > x0 && y1 > y0) box = [x0, y0, x1, y1];
  }
  var rot = inh.rotate ?? 0;
  rot = (((rot / 90).round() * 90) % 360 + 360) % 360;
  return PdfPage(
    index: index,
    objNum: objNum,
    dict: d,
    mediaBox: media,
    box: box,
    rotation: rot,
    userUnit: inh.userUnit ?? 1.0,
    resources: inh.resources,
  );
}
