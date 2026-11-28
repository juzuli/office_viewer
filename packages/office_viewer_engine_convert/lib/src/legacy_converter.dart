import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:office_viewer/office_viewer.dart';
import 'package:path/path.dart' as p;

import 'bindings.dart';

/// Converts legacy OLE Office bytes to OOXML bytes (view-only; never mutates source).
class LegacyConverter {
  /// By default the native call runs in a short-lived worker isolate (which
  /// opens its own [OfficeOxideBindings.instance]) so a slow conversion never
  /// blocks the UI isolate.
  ///
  /// Passing [bindings] keeps the call on the calling isolate instead: a
  /// loaded `DynamicLibrary` cannot be sent to another isolate. Only useful
  /// for tests and tools.
  LegacyConverter({this._bindings, this.tempRoot});

  final OfficeOxideBindings? _bindings;
  final Directory? tempRoot;

  /// Maps legacy → modern extension / format name.
  static const Map<OfficeFormat, OfficeFormat> targetFormats = {
    OfficeFormat.doc: OfficeFormat.docx,
    OfficeFormat.xls: OfficeFormat.xlsx,
    OfficeFormat.ppt: OfficeFormat.pptx,
  };

  static bool supports(OfficeFormat format) =>
      targetFormats.containsKey(format);

  /// Convert [bytes] of [legacyFormat] to OOXML bytes.
  ///
  /// Writes through a private temp file that is deleted afterwards. The
  /// caller's original path/file is never modified.
  Future<Uint8List> convert(
    Uint8List bytes,
    OfficeFormat legacyFormat, {
    int maxBytes = 50 * 1024 * 1024,
  }) async {
    final target = targetFormats[legacyFormat];
    if (target == null) {
      throw UnsupportedFormatError(
        'Convert engine does not support ${legacyFormat.name}.',
      );
    }
    if (bytes.length > maxBytes) {
      throw ResourceLimitError(
        'Bytes exceed maxBytes (${bytes.length} > $maxBytes)',
      );
    }
    if (bytes.length < 8 || !_isCfb(bytes)) {
      throw const UnsupportedFormatError(
        'Not a legacy OLE/CFB Office document.',
      );
    }

    Directory? tempDir;
    try {
      final root = tempRoot ?? Directory.systemTemp;
      tempDir = await Directory(
        p.join(
          root.path,
          'office_viewer_convert_${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create(recursive: true);

      final outPath = p.join(tempDir.path, 'converted.${target.name}');
      final bindings = _bindings;
      if (bindings != null) {
        bindings.convertToFile(
          bytes: bytes,
          format: legacyFormat.name,
          outPath: outPath,
        );
      } else {
        final failure = await _convertInWorker(
          bytes,
          legacyFormat.name,
          outPath,
        );
        if (failure != null) {
          switch (failure.kind) {
            case _FailureKind.unavailable:
              throw StateError(failure.message);
            case _FailureKind.native:
              throw CorruptDocumentError(
                'Legacy convert failed: ${failure.message}',
              );
          }
        }
      }

      final outFile = File(outPath);
      if (!await outFile.exists()) {
        throw const CorruptDocumentError('Converter produced no output file.');
      }
      final outLen = await outFile.length();
      if (outLen > maxBytes) {
        throw ResourceLimitError(
          'Converted bytes exceed maxBytes ($outLen > $maxBytes)',
        );
      }
      final out = await outFile.readAsBytes();
      if (out.length < 4 || out[0] != 0x50 || out[1] != 0x4B) {
        throw const CorruptDocumentError(
          'Converter output is not a ZIP/OOXML package.',
        );
      }
      return out;
    } on OfficeError {
      rethrow;
    } on OfficeOxideFfiException catch (e) {
      throw CorruptDocumentError('Legacy convert failed: $e');
    } on StateError catch (e) {
      throw EngineUnavailableError('$e');
    } catch (e) {
      throw CorruptDocumentError('Legacy convert failed: $e');
    } finally {
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
  }

  /// Runs the FFI conversion in a worker isolate.
  ///
  /// Only plain data crosses the boundary (bytes, format name, output path in;
  /// a small failure record out). Written as a static so the closure cannot
  /// capture `this` (and with it a non-sendable `DynamicLibrary`).
  static Future<_WorkerFailure?> _convertInWorker(
    Uint8List bytes,
    String format,
    String outPath,
  ) {
    return Isolate.run(() => _convertWorker(bytes, format, outPath));
  }

  static bool _isCfb(Uint8List head) =>
      head[0] == 0xD0 &&
      head[1] == 0xCF &&
      head[2] == 0x11 &&
      head[3] == 0xE0 &&
      head[4] == 0xA1 &&
      head[5] == 0xB1 &&
      head[6] == 0x1A &&
      head[7] == 0xE1;
}

enum _FailureKind { unavailable, native }

/// Sendable description of a failure inside the worker isolate.
final class _WorkerFailure {
  const _WorkerFailure(this.kind, this.message);
  final _FailureKind kind;
  final String message;
}

/// Entry point of the worker isolate. Re-opens the native library there
/// (statics are per isolate) and reports failures as plain data.
_WorkerFailure? _convertWorker(Uint8List bytes, String format, String outPath) {
  try {
    OfficeOxideBindings.instance.convertToFile(
      bytes: bytes,
      format: format,
      outPath: outPath,
    );
    return null;
  } on OfficeOxideFfiException catch (e) {
    return _WorkerFailure(_FailureKind.native, '$e');
  } on StateError catch (e) {
    return _WorkerFailure(_FailureKind.unavailable, '$e');
  } catch (e) {
    return _WorkerFailure(_FailureKind.native, '$e');
  }
}
