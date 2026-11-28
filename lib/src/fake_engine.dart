import 'dart:typed_data';
import 'dart:ui';

import 'engine.dart';
import 'errors.dart';
import 'format.dart';
import 'source.dart';

/// In-memory engine for tests and for developing the UI before a native
/// engine exists. Produces a visible grid so tile placement can be checked.
class FakeOfficeEngine implements OfficeEngine {
  /// [partSize] is the size of every part; [partSizes] overrides it per part
  /// index (parts beyond its length use [partSize]).
  FakeOfficeEngine({
    this.partCount = 3,
    this.kind = PartKind.page,
    this.partSize = const Size(612, 792),
    this.partSizes = const [],
  });

  final int partCount;
  final PartKind kind;
  final Size partSize;
  final List<Size> partSizes;

  final List<TileRequest> _requestLog = [];

  /// Every [TileRequest] passed to `renderTile` on handles opened by this
  /// engine, in call order. Useful for asserting which tiles a view asks for.
  List<TileRequest> get requestLog => List.unmodifiable(_requestLog);

  /// Clears [requestLog].
  void clearRequestLog() => _requestLog.clear();

  @override
  String get id => 'fake';

  @override
  bool supports(OfficeFormat format) => format != OfficeFormat.unknown;

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    final format = OfficeFormat.fromName(source.fileName);
    if (format == OfficeFormat.unknown) {
      throw const UnsupportedFormatError('Unknown file type.');
    }
    return _FakeHandle(
      format,
      partCount,
      kind,
      partSize,
      partSizes,
      _requestLog,
    );
  }
}

class _FakeHandle implements OfficeDocumentHandle {
  _FakeHandle(
    this.format,
    int count,
    PartKind kind,
    Size defaultSize,
    List<Size> sizes,
    this._log,
  ) : parts = List.generate(
        count,
        (i) => PartInfo(
          index: i,
          kind: kind,
          name: kind == PartKind.sheet ? 'Sheet${i + 1}' : null,
          size: i < sizes.length ? sizes[i] : defaultSize,
        ),
      );

  final List<TileRequest> _log;

  @override
  final OfficeFormat format;
  @override
  final List<PartInfo> parts;

  @override
  Future<RenderedTile> renderTile(TileRequest request) async {
    _log.add(request);
    final w = (request.region.width * request.scale).round().clamp(1, 4096);
    final h = (request.region.height * request.scale).round().clamp(1, 4096);
    final data = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final edge = x == 0 || y == 0;
        final o = (y * w + x) * 4;
        final v = edge ? 160 : 255;
        data[o] = v;
        data[o + 1] = v;
        data[o + 2] = v;
        data[o + 3] = 255;
      }
    }
    return RenderedTile(rgba: data, width: w, height: h);
  }

  @override
  Future<List<SearchHit>> search(String query) async => const [];

  @override
  Future<void> close() async {}
}
