import 'dart:typed_data';

import '../api/open_options.dart';
import '../errors.dart';
import '../source.dart';

/// The message for a `FileSource` on the web.
const String _filePathsUnavailable =
    'File paths are unavailable on web; use DocumentSource.bytes';

/// Web implementation: only [BytesSource] can be read. See the native one.
Future<Uint8List> readSourceBytes(
  DocumentSource source, {
  OpenOptions options = const OpenOptions(),
}) async {
  switch (source) {
    case BytesSource(:final bytes):
      if (bytes.length > options.maxBytes) {
        throw ResourceLimitError(
          'Document exceeds maxBytes (${bytes.length} > ${options.maxBytes}).',
          limit: 'maxBytes',
          actual: bytes.length,
          max: options.maxBytes,
        );
      }
      if (bytes.isEmpty) {
        throw const CorruptDocumentError('The document is empty (0 bytes).');
      }
      return bytes;
    case FileSource():
      throw const UnsupportedFormatError(_filePathsUnavailable);
  }
}

/// Reads at most the first [length] bytes of a [BytesSource].
Future<Uint8List> readSourceHead(
  DocumentSource source, {
  int length = 4096,
  OpenOptions options = const OpenOptions(),
}) async {
  switch (source) {
    case BytesSource(:final bytes):
      return bytes.length <= length
          ? bytes
          : Uint8List.sublistView(bytes, 0, length);
    case FileSource():
      throw const UnsupportedFormatError(_filePathsUnavailable);
  }
}
