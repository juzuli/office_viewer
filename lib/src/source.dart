import 'dart:typed_data';

/// Where a document comes from. Engines read it through the helpers in
/// `engine_support.dart` and never keep a platform handle to it.
sealed class DocumentSource {
  const DocumentSource({this._fileName, this.mimeType});

  final String? _fileName;

  /// The MIME type the host knows for this document, if any. Used as a
  /// fallback hint when neither the name nor the content identify it.
  final String? mimeType;

  /// The file's base name (never a full path), e.g. `report.docx`.
  String? get fileName;

  /// The lower-case extension without the dot, or null.
  String? get extension {
    final name = fileName;
    if (name == null) return null;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return null;
    return name.substring(dot + 1).toLowerCase();
  }

  /// A document in a file on disk. [fileName] overrides the name taken from
  /// [path]. `content://` and security-scoped URLs are not paths: pass bytes.
  const factory DocumentSource.file(
    String path, {
    String? fileName,
    String? mimeType,
  }) = FileSource;

  /// A document in memory.
  const factory DocumentSource.bytes(
    Uint8List bytes, {
    String? fileName,
    String? mimeType,
  }) = BytesSource;
}

/// See [DocumentSource.file].
final class FileSource extends DocumentSource {
  const FileSource(this.path, {super.fileName, super.mimeType});

  final String path;

  @override
  String get fileName => _basename(_fileName ?? path);
}

/// See [DocumentSource.bytes].
final class BytesSource extends DocumentSource {
  const BytesSource(this.bytes, {super.fileName, super.mimeType});

  final Uint8List bytes;

  @override
  String? get fileName {
    final n = _fileName;
    return n == null ? null : _basename(n);
  }
}

String _basename(String path) {
  var end = path.length;
  while (end > 0 && (path[end - 1] == '/' || path[end - 1] == r'\')) {
    end--;
  }
  final trimmed = path.substring(0, end);
  final slash = trimmed.lastIndexOf('/');
  final back = trimmed.lastIndexOf(r'\');
  final cut = slash > back ? slash : back;
  return cut < 0 ? trimmed : trimmed.substring(cut + 1);
}
