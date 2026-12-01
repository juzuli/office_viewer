import 'dart:io';
import 'dart:typed_data';

import '../api/open_options.dart';
import '../errors.dart';
import '../source.dart';

/// Reads the whole document into memory.
///
/// Enforces `options.maxBytes` from a length check **before** reading a file,
/// rejects empty documents and maps platform failures to typed errors:
/// a missing file is a [CorruptDocumentError], a denied permission an
/// [EngineUnavailableError] (both keep the cause).
Future<Uint8List> readSourceBytes(
  DocumentSource source, {
  OpenOptions options = const OpenOptions(),
}) async {
  switch (source) {
    case BytesSource(:final bytes):
      _checkSize(bytes.length, options);
      return bytes;
    case FileSource(:final path):
      final file = _fileFor(path);
      try {
        final length = await file.length();
        _checkSize(length, options);
        final bytes = await file.readAsBytes();
        _checkSize(bytes.length, options);
        return bytes;
      } on FileSystemException catch (e, st) {
        throw _mapFileError(e, path, st);
      }
  }
}

/// Reads at most the first [length] bytes. Does not read the whole file.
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
    case FileSource(:final path):
      final file = _fileFor(path);
      try {
        final raf = await file.open();
        try {
          return await raf.read(length);
        } finally {
          await raf.close();
        }
      } on FileSystemException catch (e, st) {
        throw _mapFileError(e, path, st);
      }
  }
}

File _fileFor(String path) {
  if (path.contains('://')) {
    throw EngineUnavailableError(
      'Only file system paths are supported, not "$path". Read the document '
      'and pass DocumentSource.bytes, or copy it to a file first.',
    );
  }
  return File(path);
}

void _checkSize(int length, OpenOptions options) {
  if (length > options.maxBytes) {
    throw ResourceLimitError(
      'Document exceeds maxBytes ($length > ${options.maxBytes}).',
      limit: 'maxBytes',
      actual: length,
      max: options.maxBytes,
    );
  }
  if (length == 0) {
    throw const CorruptDocumentError('The document is empty (0 bytes).');
  }
}

OfficeError _mapFileError(FileSystemException e, String path, StackTrace st) {
  final code = e.osError?.errorCode;
  if (e is PathNotFoundException || code == 2 || code == 3) {
    return CorruptDocumentError(
      'File not found: $path',
      cause: e,
      stackTrace: st,
    );
  }
  if (code == 1 || code == 13 || code == 5) {
    return EngineUnavailableError(
      'Permission denied: $path',
      cause: e,
      stackTrace: st,
    );
  }
  return CorruptDocumentError(
    'Could not read $path: ${e.message}',
    cause: e,
    stackTrace: st,
  );
}
