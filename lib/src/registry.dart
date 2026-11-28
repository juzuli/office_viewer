import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api/cancellation.dart';
import 'api/engine.dart';
import 'api/handle.dart';
import 'api/open_options.dart';
import 'engines/defaults.dart';
import 'errors.dart';
import 'format.dart';
import 'io/source_reader.dart';
import 'source.dart';

/// Picks an engine per format.
///
/// [OfficeEngineRegistry.instance] starts with the built-in engines (PDF,
/// then Office), so a host needs no setup. Engines you [register] take
/// **precedence** over the built-ins, in registration order. Create your own
/// registry (`OfficeEngineRegistry()`) in tests.
class OfficeEngineRegistry {
  /// An empty registry, or one holding [engines]. Use
  /// [OfficeEngineRegistry.withDefaults] for the built-ins.
  OfficeEngineRegistry({Iterable<OfficeEngine> engines = const []}) {
    _custom.addAll(engines);
  }

  /// A registry holding the built-in engines.
  OfficeEngineRegistry.withDefaults() {
    _builtIn.addAll(builtInEngines());
  }

  /// The shared registry, created on first use with the built-in engines.
  static final OfficeEngineRegistry instance =
      OfficeEngineRegistry.withDefaults();

  final List<OfficeEngine> _custom = [];
  final List<OfficeEngine> _builtIn = [];

  /// Engines in priority order: custom engines first, then built-ins.
  List<OfficeEngine> get engines =>
      List.unmodifiable([..._custom, ..._builtIn]);

  /// Adds [engine] before the built-ins (and after earlier custom engines).
  void register(OfficeEngine engine) => _custom.add(engine);

  /// Removes [engine] (custom or built-in). Returns whether it was present.
  bool unregister(OfficeEngine engine) =>
      _custom.remove(engine) || _builtIn.remove(engine);

  /// Removes every engine, built-in ones included.
  void clear() {
    _custom.clear();
    _builtIn.clear();
  }

  /// Restores exactly the built-in engines (custom ones are dropped).
  void resetToDefaults() {
    _custom.clear();
    _builtIn
      ..clear()
      ..addAll(builtInEngines());
  }

  Iterable<OfficeEngine> get _available => engines.where((e) => e.isAvailable);

  /// Formats at least one available engine opens.
  Set<OfficeFormat> get supportedFormats => {
    for (final e in _available)
      for (final f in e.formats)
        if (f != OfficeFormat.unknown) f,
  };

  /// File extensions of [supportedFormats], sorted, for file pickers.
  List<String> get supportedExtensions =>
      [for (final f in supportedFormats) ...f.extensions]..sort();

  /// MIME types of [supportedFormats], sorted.
  List<String> get supportedMimeTypes =>
      [for (final f in supportedFormats) ...f.mimeTypes]..sort();

  bool isSupportedFormat(OfficeFormat format) =>
      format != OfficeFormat.unknown &&
      _available.any((e) => e.supports(format));

  /// Whether [extension] (`docx`, `.DOCX`) names a supported format.
  bool isSupportedExtension(String extension) =>
      isSupportedFormat(OfficeFormat.fromExtension(extension));

  bool isSupportedMimeType(String mimeType) =>
      isSupportedFormat(OfficeFormat.fromMimeType(mimeType));

  /// Whether the format of [fileName] (by extension) is supported.
  bool isSupportedFileName(String fileName) =>
      isSupportedFormat(OfficeFormat.fromName(fileName));

  /// The first engine that supports [format].
  ///
  /// Throws [EngineUnavailableError] when no engine is registered at all and
  /// [UnsupportedFormatError] when none supports [format].
  OfficeEngine pick(OfficeFormat format) {
    final all = engines;
    for (final e in all) {
      if (e.supports(format)) return e;
    }
    if (all.isEmpty) {
      throw const EngineUnavailableError('No office engine registered.');
    }
    // An engine that handles the format exists but cannot run here (no PDF
    // renderer on Linux): say so instead of "unsupported".
    for (final e in all) {
      if (!e.isAvailable && e.formats.contains(format)) {
        throw EngineUnavailableError(
          e.unavailableReason ??
              'The ${e.id} engine is not available on this platform.',
        );
      }
    }
    throw UnsupportedFormatError(_unsupportedMessage(format));
  }

  static String _unsupportedMessage(OfficeFormat format) => switch (format) {
    OfficeFormat.odt ||
    OfficeFormat.ods ||
    OfficeFormat.odp ||
    OfficeFormat.csv ||
    OfficeFormat.txt => '.${format.name} files are not supported yet.',
    OfficeFormat.unknown => 'Unrecognised document type.',
    _ => 'No engine supports ${format.name}.',
  };

  /// Reads the head of [source] and decides what it is.
  ///
  /// Content wins over the name: a PDF called `a.docx` is a PDF. A file that
  /// cannot be read at all is judged by name and MIME type alone, so the
  /// engine reports the precise read error. Empty documents throw
  /// [CorruptDocumentError] before any dispatch.
  Future<FormatDetection> detect(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    Uint8List? head;
    try {
      head = await readSourceHead(
        source,
        length: FormatDetection.headBytes,
        options: options,
      );
    } on CorruptDocumentError {
      // Missing/unreadable file: let the engine report it precisely.
    } on EngineUnavailableError {
      // Same for permission errors and unsupported path schemes.
    }
    if (head != null && head.isEmpty) {
      throw const CorruptDocumentError('The document is empty (0 bytes).');
    }
    return FormatDetection.detect(
      head: head,
      fileName: source.fileName,
      mimeType: source.mimeType,
    );
  }

  /// Detects the format, picks an engine and opens [source].
  ///
  /// If the engine reports a [FormatMismatchError] the open is re-dispatched
  /// **once** to an engine that supports the actual format. Anything that is
  /// not an [OfficeError] becomes an [UnexpectedEngineError];
  /// [OperationCancelledException] passes through.
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    options.cancel.throwIfCancelled();
    final detection = await detect(source, options: options);
    options.cancel.throwIfCancelled();
    if (detection.format == OfficeFormat.unknown) {
      if (engines.isEmpty) {
        throw const EngineUnavailableError('No office engine registered.');
      }
      throw UnsupportedFormatError(
        'Unrecognised document type'
        '${source.fileName == null ? '' : ' for "${source.fileName}"'}.',
      );
    }
    final engine = pick(detection.format);
    try {
      return await _openWith(engine, source, options);
    } on FormatMismatchError catch (mismatch) {
      if (mismatch.actual == OfficeFormat.unknown ||
          mismatch.actual == detection.format) {
        rethrow;
      }
      final other = pick(mismatch.actual);
      return _openWith(other, source, options);
    }
  }

  Future<OfficeDocumentHandle> _openWith(
    OfficeEngine engine,
    DocumentSource source,
    OpenOptions options,
  ) async {
    try {
      final handle = await engine.open(source, options: options);
      if (options.cancel.isCancelled) {
        unawaited(handle.close().catchError((Object _) {}));
        throw const OperationCancelledException();
      }
      return handle;
    } on OfficeError {
      rethrow;
    } on OperationCancelledException {
      rethrow;
    } catch (e, st) {
      throw UnexpectedEngineError(e, st, engineId: engine.id);
    }
  }

  /// Warms every available engine up (fonts, native backends). Failures are
  /// logged, never thrown.
  Future<void> warmUp() async {
    await Future.wait([
      for (final e in _available)
        e.warmUp().catchError((Object err) {
          debugPrint('OfficeEngineRegistry: ${e.id} warmUp failed: $err');
        }),
    ]);
  }
}

/// Library-level helpers.
abstract final class OfficeViewer {
  /// Optionally preloads fonts and initialises the PDF backend so the first
  /// document opens faster. Call it once at startup; never required.
  static Future<void> warmUp({OfficeEngineRegistry? registry}) =>
      (registry ?? OfficeEngineRegistry.instance).warmUp();
}
