import 'dart:convert';
import 'dart:typed_data';

import '../../../../errors.dart';
import '../../container/zip_index.dart';
import '../../limits.dart';
import '../xml/guarded_parse.dart';
import 'content_types.dart';
import 'relationships.dart';

/// Read-only OPC view over a [ZipIndex].
///
/// Nothing is inflated until a part is asked for ([readPartBytes] /
/// [readPartUtf8]); every inflate is guarded per entry (declared size and
/// compression ratio, before inflating) and every XML part is pre-scanned for
/// depth and element floods before a parser sees it.
class PackageReader {
  PackageReader._({
    required this.limits,
    required this.index,
    required this.contentTypes,
    required this.warnings,
  });

  final ResourceLimits limits;

  /// The zip this package reads from (shared, parsed once).
  final ZipIndex index;
  final List<String> warnings;
  final ContentTypes contentTypes;

  /// Normalised (lower-case) part names.
  Iterable<String> get partNames => index.names.map(ZipIndex.normalize);

  bool hasPart(String partPath) => index.contains(partPath);

  Uint8List? readPartBytes(String partPath) => index.read(partPath);

  /// The part as UTF-8 text; XML parts are depth/element-guarded first.
  String? readPartUtf8(String partPath) {
    final bytes = index.read(partPath);
    if (bytes == null) return null;
    final lower = partPath.toLowerCase();
    if (lower.endsWith('.xml') ||
        lower.endsWith('.rels') ||
        lower.endsWith('.vml')) {
      guardXmlBytes(bytes, limits, name: partPath);
    }
    try {
      // Must decode as UTF-8 — String.fromCharCodes treats bytes as code units
      // and corrupts multi-byte characters (e.g. smart quotes → Ã□).
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      warnings.add('Non-UTF-8 part: $partPath');
      return null;
    }
  }

  Relationships relationshipsForPart(String partPath) {
    final relsPath = Relationships.relsPathForPart(partPath);
    final text = readPartUtf8(relsPath);
    if (text == null) return Relationships(const []);
    return Relationships.parse(text);
  }

  Relationships rootRelationships() {
    final text = readPartUtf8('_rels/.rels');
    if (text == null) return Relationships(const []);
    return Relationships.parse(text);
  }

  /// Parses the zip of [compressedBytes] and wraps it.
  static PackageReader open(
    Uint8List compressedBytes, {
    ResourceLimits limits = ResourceLimits.defaults,
    int? maxBytes,
  }) => PackageReader.fromIndex(
    ZipIndex.parse(compressedBytes, limits: limits, maxBytes: maxBytes),
  );

  /// Wraps an already parsed [index] (the pipeline parses each zip once).
  static PackageReader fromIndex(ZipIndex index) {
    final warnings = <String>[];
    final ctBytes = index.read('[Content_Types].xml');
    ContentTypes types;
    if (ctBytes == null) {
      warnings.add('Missing [Content_Types].xml');
      types = ContentTypes(defaults: const {}, overrides: const {});
    } else {
      guardXmlBytes(ctBytes, index.limits, name: '[Content_Types].xml');
      types = ContentTypes.parse(utf8.decode(ctBytes, allowMalformed: true));
    }
    return PackageReader._(
      limits: index.limits,
      index: index,
      contentTypes: types,
      warnings: warnings,
    );
  }
}

/// Maps zip-level failures that happen while *reading* an optional part to a
/// warning instead of failing the document. Limit breaches always propagate.
T? softRead<T>(T Function() read, List<String> warnings, String what) {
  try {
    return read();
  } on ResourceLimitError {
    rethrow;
  } on CorruptDocumentError catch (e) {
    warnings.add('$what: ${e.message}');
    return null;
  }
}
