import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'bindings.dart';

/// The legacy binary Office formats the oracle can convert.
enum LegacyFormat {
  doc('docx'),
  xls('xlsx'),
  ppt('pptx');

  const LegacyFormat(this.targetExtension);

  /// The OOXML extension the conversion produces.
  final String targetExtension;

  /// The format for a file name or extension such as `report.DOC`, or null.
  static LegacyFormat? fromName(String name) {
    final dot = name.lastIndexOf('.');
    final ext = (dot < 0 ? name : name.substring(dot + 1)).toLowerCase();
    for (final f in values) {
      if (f.name == ext) return f;
    }
    return null;
  }
}

/// Why a conversion failed.
final class LegacyConvertException implements Exception {
  LegacyConvertException(this.message);
  final String message;
  @override
  String toString() => 'LegacyConvertException: $message';
}

/// Converts legacy OLE Office bytes to OOXML bytes.
///
/// Dev tooling only: produces the reference ("oracle") output that the
/// pure-Dart legacy readers are compared against. Never mutates the source.
class LegacyConverter {
  /// By default the native call runs in a short-lived worker isolate (which
  /// opens its own [OfficeOxideBindings.instance]). Passing [bindings] keeps
  /// the call on the calling isolate: a loaded `DynamicLibrary` cannot be
  /// sent to another isolate.
  LegacyConverter({this._bindings, this.tempRoot});

  final OfficeOxideBindings? _bindings;
  final Directory? tempRoot;

  /// Convert [bytes] of [format] to OOXML bytes, through a private temp file
  /// that is deleted afterwards.
  Future<Uint8List> convert(
    Uint8List bytes,
    LegacyFormat format, {
    int maxBytes = 50 * 1024 * 1024,
  }) async {
    if (bytes.length > maxBytes) {
      throw LegacyConvertException(
        'Bytes exceed maxBytes (${bytes.length} > $maxBytes)',
      );
    }
    if (bytes.length < 8 || !_isCfb(bytes)) {
      throw LegacyConvertException('Not a legacy OLE/CFB Office document.');
    }

    Directory? tempDir;
    try {
      final root = tempRoot ?? Directory.systemTemp;
      tempDir = await Directory(
        p.join(
          root.path,
          'office_oxide_oracle_${DateTime.now().microsecondsSinceEpoch}',
        ),
      ).create(recursive: true);

      final outPath = p.join(
        tempDir.path,
        'converted.${format.targetExtension}',
      );
      final bindings = _bindings;
      if (bindings != null) {
        bindings.convertToFile(
          bytes: bytes,
          format: format.name,
          outPath: outPath,
        );
      } else {
        final failure = await _convertInWorker(bytes, format.name, outPath);
        if (failure != null) {
          throw LegacyConvertException(failure);
        }
      }

      final outFile = File(outPath);
      if (!await outFile.exists()) {
        throw LegacyConvertException('Converter produced no output file.');
      }
      final out = await outFile.readAsBytes();
      if (out.length < 4 || out[0] != 0x50 || out[1] != 0x4B) {
        throw LegacyConvertException(
          'Converter output is not a ZIP/OOXML package.',
        );
      }
      return out;
    } on LegacyConvertException {
      rethrow;
    } on OfficeOxideFfiException catch (e) {
      throw LegacyConvertException('Legacy convert failed: $e');
    } catch (e) {
      throw LegacyConvertException('Legacy convert failed: $e');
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

  /// Runs the FFI conversion in a worker isolate and reports a failure
  /// message (or null). Static so the closure cannot capture `this` (and with
  /// it a non-sendable `DynamicLibrary`).
  static Future<String?> _convertInWorker(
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

/// Entry point of the worker isolate. Re-opens the native library there
/// (statics are per isolate) and reports failures as a message.
String? _convertWorker(Uint8List bytes, String format, String outPath) {
  try {
    OfficeOxideBindings.instance.convertToFile(
      bytes: bytes,
      format: format,
      outPath: outPath,
    );
    return null;
  } on OfficeOxideFfiException catch (e) {
    return 'Legacy convert failed: $e';
  } on StateError catch (e) {
    return '$e';
  } catch (e) {
    return 'Legacy convert failed: $e';
  }
}
