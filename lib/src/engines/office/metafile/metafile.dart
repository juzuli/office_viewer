import 'dart:typed_data';

import '../../../support/inflate.dart' as inflate;
import '../limits.dart';
import 'emf_reader.dart';
import 'wmf_reader.dart';

// The parsed form of a Windows metafile (WMF, [MS-WMF]; EMF, [MS-EMF]).
//
// Pure Dart (no `dart:ui`): a [Metafile] is plain objects and typed data, so
// it can be parsed on a worker isolate and handed back. The WMF and EMF
// readers both turn their records into the one record set below; the player
// (`metafile_player.dart`) replays it onto a canvas.

/// Which metafile flavour a [Metafile] was read from.
enum MetafileFormat { wmf, emf }

/// GDI constants shared by the readers and the player ([MS-WMF] 2.1,
/// [MS-EMF] 2.1).
abstract final class Gdi {
  // Background modes.
  static const int transparent = 1;
  static const int opaque = 2;

  // Poly fill modes.
  static const int alternate = 1;
  static const int winding = 2;

  // Map modes.
  static const int mmText = 1;
  static const int mmLoMetric = 2;
  static const int mmHiMetric = 3;
  static const int mmLoEnglish = 4;
  static const int mmHiEnglish = 5;
  static const int mmTwips = 6;
  static const int mmIsotropic = 7;
  static const int mmAnisotropic = 8;

  // Binary raster operations (ROP2).
  static const int r2Black = 1;
  static const int r2NotCopyPen = 4;
  static const int r2Nop = 11;
  static const int r2CopyPen = 13;
  static const int r2White = 16;

  // Text alignment.
  static const int taUpdateCp = 0x0001;
  static const int taRight = 0x0002;
  static const int taCenter = 0x0006;
  static const int taBottom = 0x0008;
  static const int taBaseline = 0x0018;

  // ExtTextOut options.
  static const int etoOpaque = 0x0002;
  static const int etoClipped = 0x0004;
  static const int etoGlyphIndex = 0x0010;
  static const int etoNoRect = 0x0100;
  static const int etoSmallChars = 0x0200;
  static const int etoPdy = 0x2000;

  // Pen styles.
  static const int psSolid = 0;
  static const int psDash = 1;
  static const int psDot = 2;
  static const int psDashDot = 3;
  static const int psDashDotDot = 4;
  static const int psNull = 5;
  static const int psInsideFrame = 6;
  static const int psUserStyle = 7;
  static const int psAlternate = 8;
  static const int psStyleMask = 0x000F;
  static const int psEndCapSquare = 0x0100;
  static const int psEndCapFlat = 0x0200;
  static const int psEndCapMask = 0x0F00;
  static const int psJoinBevel = 0x1000;
  static const int psJoinMiter = 0x2000;
  static const int psJoinMask = 0xF000;
  static const int psGeometric = 0x00010000;

  // Brush styles.
  static const int bsSolid = 0;
  static const int bsNull = 1;
  static const int bsHatched = 2;
  static const int bsPattern = 3;
  static const int bsDibPattern = 5;
  static const int bsDibPatternPt = 6;

  // Hatch styles.
  static const int hsHorizontal = 0;
  static const int hsVertical = 1;
  static const int hsFDiagonal = 2;
  static const int hsBDiagonal = 3;
  static const int hsCross = 4;
  static const int hsDiagCross = 5;

  // Character sets.
  static const int ansiCharset = 0;
  static const int defaultCharset = 1;
  static const int symbolCharset = 2;

  // Arc directions.
  static const int adCounterClockwise = 1;
  static const int adClockwise = 2;

  // Region combine modes.
  static const int rgnAnd = 1;
  static const int rgnOr = 2;
  static const int rgnXor = 3;
  static const int rgnDiff = 4;
  static const int rgnCopy = 5;

  // Stretch modes.
  static const int halftone = 4;

  // PolyDraw point types.
  static const int ptCloseFigure = 0x01;
  static const int ptLineTo = 0x02;
  static const int ptBezierTo = 0x04;
  static const int ptMoveTo = 0x06;

  // Stock objects (EMF object indexes with the high bit set). The model
  // stores stock object n as the index -(n + 1), which is web safe.
  static const int stockFlag = 0x80000000;

  /// The model index of stock object [n].
  static int stockIndex(int n) => -n - 1;
  static const int whiteBrush = 0;
  static const int ltGrayBrush = 1;
  static const int grayBrush = 2;
  static const int dkGrayBrush = 3;
  static const int blackBrush = 4;
  static const int nullBrush = 5;
  static const int whitePen = 6;
  static const int blackPen = 7;
  static const int nullPen = 8;
  static const int systemFont = 13;
  static const int defaultPalette = 15;
  static const int dcBrush = 18;
  static const int dcPen = 19;

  // ROP3 codes (the high word of a ternary raster operation).
  static const int ropBlackness = 0x00;
  static const int ropNotSrcErase = 0x11;
  static const int ropNotSrcCopy = 0x33;
  static const int ropSrcErase = 0x44;
  static const int ropDstInvert = 0x55;
  static const int ropPatInvert = 0x5A;
  static const int ropSrcInvert = 0x66;
  static const int ropSrcAnd = 0x88;
  static const int ropNop = 0xAA;
  static const int ropMergePaint = 0xBB;
  static const int ropMergeCopy = 0xC0;
  static const int ropSrcCopy = 0xCC;
  static const int ropSrcPaint = 0xEE;
  static const int ropPatCopy = 0xF0;
  static const int ropPatPaint = 0xFB;
  static const int ropWhiteness = 0xFF;

  /// The ROP3 index of a 32-bit ternary raster operation.
  static int rop3(int rop) => (rop >> 16) & 0xFF;

  /// AlphaBlend `AlphaFormat`: the source has per-pixel (premultiplied)
  /// alpha.
  static const int acSrcAlpha = 0x01;
}

/// A device-independent bitmap carried by a record: the
/// `BITMAPINFOHEADER` / `BITMAPCOREHEADER` with its colour table or masks
/// ([info]) and the pixel data ([bits]), both copied out of the file.
///
/// Identity matters: the renderer decodes each instance once and the player
/// looks the decoded image up by instance.
class MfDib {
  MfDib(this.info, this.bits);

  final Uint8List info;
  final Uint8List bits;

  int get byteSize => info.length + bits.length;
}

/// A graphics object of the object table.
sealed class MfObject {
  const MfObject();
}

/// A pen. [width] is in logical units (0 is one device pixel); [style] keeps
/// the end-cap, join and geometric flags. [styleEntries] are the dash and gap
/// lengths of a `PS_USERSTYLE` pen. A [cosmetic] pen (`ExtCreatePen` without
/// `PS_GEOMETRIC`) is one device pixel wide whatever the transform.
class MfPen extends MfObject {
  const MfPen({
    required this.style,
    required this.width,
    required this.color,
    this.styleEntries,
    this.cosmetic = false,
  });

  final int style;
  final double width;
  final bool cosmetic;

  /// `0x00BBGGRR`.
  final int color;
  final Int32List? styleEntries;

  int get lineStyle => style & Gdi.psStyleMask;
  bool get isNull => lineStyle == Gdi.psNull;
}

/// A brush. A pattern brush carries its bitmap; [mono] marks a monochrome
/// pattern drawn in the text and background colours (`CreateMonoBrush`,
/// WMF `META_CREATEPATTERNBRUSH` with a 1-bit bitmap).
class MfBrush extends MfObject {
  const MfBrush({
    required this.style,
    this.color = 0,
    this.hatch = 0,
    this.pattern,
    this.mono = false,
  });

  final int style;

  /// `0x00BBGGRR`.
  final int color;
  final int hatch;
  final MfDib? pattern;
  final bool mono;

  bool get isNull => style == Gdi.bsNull;
}

/// A logical font (`LOGFONT`). [height] < 0 is the em height, > 0 the cell
/// height, both in logical units; [escapement] is in tenths of a degree.
class MfFont extends MfObject {
  const MfFont({
    required this.height,
    this.width = 0,
    this.escapement = 0,
    this.orientation = 0,
    this.weight = 400,
    this.italic = false,
    this.underline = false,
    this.strikeOut = false,
    this.charSet = Gdi.ansiCharset,
    this.face = '',
  });

  final int height;
  final int width;
  final int escapement;
  final int orientation;
  final int weight;
  final bool italic;
  final bool underline;
  final bool strikeOut;
  final int charSet;
  final String face;
}

/// A logical palette: `0x00BBGGRR` entries.
class MfPalette extends MfObject {
  const MfPalette(this.colors);

  final Uint32List colors;
}

/// A region as rectangles (`left, top, right, bottom` quadruples).
class MfRegion extends MfObject {
  const MfRegion(this.rects);

  final Int32List rects;
}

/// An object that only occupies a table slot (colour spaces, unsupported
/// kinds).
class MfOtherObject extends MfObject {
  const MfOtherObject();
}

/// One metafile record, already decoded.
sealed class MfRecord {
  const MfRecord();
}

/// Which window/viewport value an [MfSetOrgExt] changes.
enum MfOrgExt {
  windowOrg,
  windowExt,
  viewportOrg,
  viewportExt,
  offsetWindowOrg,
  offsetViewportOrg,
}

class MfSetOrgExt extends MfRecord {
  const MfSetOrgExt(this.kind, this.x, this.y);

  final MfOrgExt kind;
  final int x;
  final int y;
}

/// `ScaleWindowExtEx` / `ScaleViewportExtEx`.
class MfScaleExt extends MfRecord {
  const MfScaleExt({
    required this.viewport,
    required this.xNum,
    required this.xDenom,
    required this.yNum,
    required this.yDenom,
  });

  final bool viewport;
  final int xNum;
  final int xDenom;
  final int yNum;
  final int yDenom;
}

/// Which device-context value an [MfSetValue] sets.
enum MfValue {
  bkMode,
  mapMode,
  polyFillMode,
  rop2,
  stretchBltMode,
  textAlign,
  arcDirection,

  /// `0x00BBGGRR`.
  bkColor,

  /// `0x00BBGGRR`.
  textColor,
  miterLimit,
}

class MfSetValue extends MfRecord {
  const MfSetValue(this.what, this.value);

  final MfValue what;
  final int value;
}

class MfSetBrushOrg extends MfRecord {
  const MfSetBrushOrg(this.x, this.y);

  final int x;
  final int y;
}

class MfSaveDc extends MfRecord {
  const MfSaveDc();
}

/// `RestoreDC`: [saved] < 0 is relative to the current state, > 0 absolute.
class MfRestoreDc extends MfRecord {
  const MfRestoreDc(this.saved);

  final int saved;
}

/// How an [MfWorldTransform] combines with the current world transform
/// (`MWT_*`; `set` is also `SetWorldTransform`).
enum MfXformMode { identity, leftMultiply, rightMultiply, set }

/// A world transform `x' = m11 x + m21 y + dx`, `y' = m12 x + m22 y + dy`.
class MfWorldTransform extends MfRecord {
  const MfWorldTransform(
    this.mode,
    this.m11,
    this.m12,
    this.m21,
    this.m22,
    this.dx,
    this.dy,
  );

  final MfXformMode mode;
  final double m11;
  final double m12;
  final double m21;
  final double m22;
  final double dx;
  final double dy;
}

/// Stores [object] at [index] of the object table.
class MfCreateObject extends MfRecord {
  const MfCreateObject(this.index, this.object);

  final int index;
  final MfObject object;
}

/// Selects table object [index]; a negative index is stock object
/// `-index - 1` (see [stockIndex]).
class MfSelectObject extends MfRecord {
  const MfSelectObject(this.index);

  final int index;
}

class MfDeleteObject extends MfRecord {
  const MfDeleteObject(this.index);

  final int index;
}

class MfMoveTo extends MfRecord {
  const MfMoveTo(this.x, this.y);

  final int x;
  final int y;
}

class MfLineTo extends MfRecord {
  const MfLineTo(this.x, this.y);

  final int x;
  final int y;
}

enum MfPolyKind { polygon, polyline, polyBezier, polyBezierTo, polylineTo }

/// A poly record: [points] are `x, y` pairs in logical units.
class MfPoly extends MfRecord {
  const MfPoly(this.kind, this.points);

  final MfPolyKind kind;
  final Int32List points;
}

/// `PolyPolygon` ([closed]) or `PolyPolyline`.
class MfPolyPoly extends MfRecord {
  const MfPolyPoly({
    required this.closed,
    required this.counts,
    required this.points,
  });

  final bool closed;
  final Int32List counts;
  final Int32List points;
}

/// `PolyDraw`: points with `PT_*` types.
class MfPolyDraw extends MfRecord {
  const MfPolyDraw(this.points, this.types);

  final Int32List points;
  final Uint8List types;
}

enum MfShapeKind { rectangle, ellipse, roundRect }

/// A box shape in logical units; [cornerW]/[cornerH] are the full width and
/// height of a round rectangle's corner ellipse.
class MfShape extends MfRecord {
  const MfShape(
    this.kind,
    this.left,
    this.top,
    this.right,
    this.bottom, {
    this.cornerW = 0,
    this.cornerH = 0,
  });

  final MfShapeKind kind;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final int cornerW;
  final int cornerH;
}

enum MfArcKind { arc, arcTo, chord, pie }

/// An elliptical arc in the box, from the radial through ([x1], [y1]) to the
/// radial through ([x2], [y2]).
class MfArc extends MfRecord {
  const MfArc(
    this.kind,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.x1,
    this.y1,
    this.x2,
    this.y2,
  );

  final MfArcKind kind;
  final int left;
  final int top;
  final int right;
  final int bottom;
  final int x1;
  final int y1;
  final int x2;
  final int y2;
}

/// `AngleArc`: angles in degrees, counter-clockwise.
class MfAngleArc extends MfRecord {
  const MfAngleArc(this.x, this.y, this.radius, this.start, this.sweep);

  final int x;
  final int y;
  final double radius;
  final double start;
  final double sweep;
}

class MfSetPixel extends MfRecord {
  const MfSetPixel(this.x, this.y, this.color);

  final int x;
  final int y;

  /// `0x00BBGGRR`.
  final int color;
}

enum MfPathOp {
  begin,
  end,
  closeFigure,
  fill,
  strokeAndFill,
  stroke,
  flatten,
  widen,
  abort,
}

class MfPathRecord extends MfRecord {
  const MfPathRecord(this.op);

  final MfPathOp op;
}

/// `SelectClipPath` with an `RGN_*` [mode].
class MfSelectClipPath extends MfRecord {
  const MfSelectClipPath(this.mode);

  final int mode;
}

/// `IntersectClipRect` or ([exclude]) `ExcludeClipRect`, logical units.
class MfClipRect extends MfRecord {
  const MfClipRect(
    this.left,
    this.top,
    this.right,
    this.bottom, {
    required this.exclude,
  });

  final int left;
  final int top;
  final int right;
  final int bottom;
  final bool exclude;
}

class MfOffsetClip extends MfRecord {
  const MfOffsetClip(this.dx, this.dy);

  final int dx;
  final int dy;
}

/// Combines the clip with [rects] by the `RGN_*` [mode]. Null [rects] with
/// `RGN_COPY` resets the clip. EMF regions are in device units ([logical]
/// false); WMF regions in logical units.
class MfSetClipRegion extends MfRecord {
  const MfSetClipRegion(this.mode, this.rects, {required this.logical});

  final int mode;
  final Int32List? rects;
  final bool logical;
}

enum MfRegionOp { fill, frame, paint, invert }

/// `FillRgn` / `FrameRgn` / `PaintRgn` / `InvertRgn` over [rects] (logical
/// units). [brush] is an object index (negative for a stock object, as in
/// [MfSelectObject]), or null for the selected brush.
class MfRegionPaint extends MfRecord {
  const MfRegionPaint(
    this.op,
    this.rects, {
    this.brush,
    this.frameW = 1,
    this.frameH = 1,
  });

  final MfRegionOp op;
  final Int32List rects;
  final int? brush;
  final int frameW;
  final int frameH;
}

/// A text output. [text] is a Unicode string; [ansi] 8-bit bytes decoded at
/// playback with the selected font's character set. [rect] (`l, t, r, b`)
/// is the opaque / clip rectangle when present. [dx] are the character
/// advances (pairs `dx, dy` when [Gdi.etoPdy] is set).
class MfText extends MfRecord {
  const MfText({
    required this.x,
    required this.y,
    this.text,
    this.ansi,
    this.options = 0,
    this.rect,
    this.dx,
  });

  final int x;
  final int y;
  final String? text;
  final Uint8List? ansi;
  final int options;
  final Int32List? rect;
  final Int32List? dx;
}

/// How an [MfBlit] reads its source rectangle and blends.
enum MfBlitKind {
  /// BitBlt / StretchBlt style: the source origin is the bitmap's top-left.
  blt,

  /// StretchDIBits: a bottom-up DIB's source origin is its lower-left.
  dibits,

  /// SetDIBitsToDevice: drawn at one device pixel per bitmap pixel.
  toDevice,

  /// AlphaBlend: [MfBlit.extra] holds `SourceConstantAlpha | AlphaFormat << 8`.
  alphaBlend,

  /// TransparentBlt: [MfBlit.extra] is the transparent `0x00BBGGRR`.
  transparent,

  /// MaskBlt: [MfBlit.mask] selects where the source is drawn.
  mask,
}

/// A bitmap block transfer. Destination in logical units, source in bitmap
/// pixels (a zero source size means the whole bitmap). Without a [dib] it is
/// a pattern blit (`PatBlt`).
class MfBlit extends MfRecord {
  const MfBlit({
    required this.kind,
    required this.rop,
    required this.dstX,
    required this.dstY,
    required this.dstW,
    required this.dstH,
    this.srcX = 0,
    this.srcY = 0,
    this.srcW = 0,
    this.srcH = 0,
    this.dib,
    this.mask,
    this.extra = 0,
  });

  final MfBlitKind kind;
  final int rop;
  final int dstX;
  final int dstY;
  final int dstW;
  final int dstH;
  final int srcX;
  final int srcY;
  final int srcW;
  final int srcH;
  final MfDib? dib;
  final MfDib? mask;
  final int extra;
}

/// `GradientFill`. [vertices]: `x, y, red, green, blue, alpha` per vertex
/// (16-bit channels); [indices] two per rectangle or three per triangle.
class MfGradientFill extends MfRecord {
  const MfGradientFill(this.mode, this.vertices, this.indices);

  /// 0 horizontal rectangles, 1 vertical rectangles, 2 triangles.
  final int mode;
  final Int32List vertices;
  final Int32List indices;
}

/// A parsed metafile.
///
/// Playback maps logical coordinates to a **device space** and the
/// rectangle ([originX], [originY]) + ([extentX], [extentY]) of that device
/// space onto the output image. For an EMF the device space is the reference
/// device in pixels and the rectangle is `rclFrame`; for a WMF it is the
/// reference window (the placeable header's box, else the first window the
/// file sets, else the extent of what it draws), and an extent may be
/// negative (the axis is flipped).
class Metafile {
  const Metafile({
    required this.format,
    required this.originX,
    required this.originY,
    required this.extentX,
    required this.extentY,
    required this.records,
    this.pxPerMmX = 96 / 25.4,
    this.pxPerMmY = 96 / 25.4,
    this.unitsPerInch,
    this.faces = const {},
    this.truncated = false,
    this.byteSize = 0,
  });

  final MetafileFormat format;
  final double originX;
  final double originY;
  final double extentX;
  final double extentY;

  /// Reference device pixels per millimetre (EMF fixed map modes).
  final double pxPerMmX;
  final double pxPerMmY;

  /// Logical units per inch of a WMF with a placeable header.
  final double? unitsPerInch;
  final List<MfRecord> records;

  /// Font face names the records use.
  final Set<String> faces;

  /// The file ended inside a record (or before EOF); what was read is kept.
  final bool truncated;

  /// Approximate memory held by the model (cache budgeting).
  final int byteSize;

  /// Height over width of the picture.
  double get aspect => (extentY.abs() / extentX.abs()).clamp(1e-3, 1e3);
}

/// Which metafile [bytes] hold by their magic, or null.
///
/// EMF: an `EMR_HEADER` (type 1) with the `" EMF"` signature at offset 40.
/// WMF: the placeable key `D7 CD C6 9A`, or a `META_HEADER` of type 1 or 2,
/// 9 header words and version 0x0100 / 0x0300.
MetafileFormat? sniffMetafile(Uint8List bytes) {
  if (bytes.length >= 44 &&
      bytes[0] == 1 &&
      bytes[1] == 0 &&
      bytes[2] == 0 &&
      bytes[3] == 0 &&
      bytes[40] == 0x20 &&
      bytes[41] == 0x45 &&
      bytes[42] == 0x4D &&
      bytes[43] == 0x46) {
    return MetafileFormat.emf;
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0xD7 &&
      bytes[1] == 0xCD &&
      bytes[2] == 0xC6 &&
      bytes[3] == 0x9A) {
    return MetafileFormat.wmf;
  }
  if (bytes.length >= 6 &&
      (bytes[0] == 1 || bytes[0] == 2) &&
      bytes[1] == 0 &&
      bytes[2] == 9 &&
      bytes[3] == 0 &&
      bytes[4] == 0 &&
      (bytes[5] == 1 || bytes[5] == 3)) {
    return MetafileFormat.wmf;
  }
  return null;
}

/// Whether [bytes] start like a gzip stream (`.emz` / `.wmz`).
bool isGzip(Uint8List bytes) =>
    bytes.length >= 18 && bytes[0] == 0x1F && bytes[1] == 0x8B;

/// Parses a WMF or EMF (gzip-compressed when [gzip], or when the bytes say
/// so). Returns null for anything that is not a readable metafile or breaks
/// a limit; never throws.
Metafile? readMetafile(
  Uint8List bytes, {
  ResourceLimits limits = ResourceLimits.defaults,
  bool gzip = false,
}) {
  try {
    var data = bytes;
    if (gzip || isGzip(bytes)) {
      final out = gunzipBounded(bytes, limits);
      if (out == null) return null;
      data = out;
    }
    return switch (sniffMetafile(data)) {
      MetafileFormat.emf => readEmf(data, limits: limits),
      MetafileFormat.wmf => readWmf(data, limits: limits),
      null => null,
    };
  } catch (_) {
    return null;
  }
}

/// Inflates a gzip member, bounded by `maxUncompressedBytes` and
/// `maxCompressionRatio`; null when it is not gzip, is corrupt or too big.
Uint8List? gunzipBounded(Uint8List gz, ResourceLimits limits) {
  if (!isGzip(gz)) return null;
  final cap = [
    limits.maxUncompressedBytes,
    gz.length * limits.maxCompressionRatio,
  ].reduce((a, b) => a < b ? a : b);
  try {
    final out = inflate.gunzip(gz, maxBytes: cap);
    return out.isEmpty ? null : out;
  } catch (_) {
    return null;
  }
}

/// Thrown by the readers when a [ResourceLimits] field is exceeded; turned
/// into a null result.
class MetafileLimitBreach implements Exception {
  const MetafileLimitBreach(this.limit);

  final String limit;

  @override
  String toString() => 'MetafileLimitBreach($limit)';
}
