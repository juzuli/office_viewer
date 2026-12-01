import 'dart:async';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/links.dart';
import '../../api/open_options.dart';
import '../../api/outline.dart';
import '../../api/text.dart';
import '../../source.dart';
import 'dartpdf/dart_pdf_document.dart' show PdfLimits;
import 'pdf_structure.dart';
import 'worker/pdf_worker.dart';
import 'worker/pdf_worker_factory.dart' as platform;

/// The pure-Dart PDF layer as the engine's [PdfStructureProvider].
///
/// Each document gets a long-lived worker (an isolate on native platforms,
/// inline on the web) that owns the parsed file, its caches and the
/// decrypt-and-rewrite writer. The UI isolate only receives plain data:
/// sizes, labels, `PartText`, links and outline entries.
final class DartPdfStructureProvider extends PdfStructureProvider {
  /// [workerFactory] and [workerReadsFiles] default to the platform worker;
  /// tests pass `InlinePdfWorker.new` (which takes bytes only).
  DartPdfStructureProvider({
    PdfWorkerFactory? workerFactory,
    bool? workerReadsFiles,
    this.limits = PdfLimits.defaults,
  }) : _factory = workerFactory ?? platform.createPdfWorker,
       _readsFiles =
           workerReadsFiles ??
           (workerFactory == null ? platform.pdfWorkerReadsFiles : false);

  final PdfWorkerFactory _factory;
  final bool _readsFiles;

  /// Parser limits (decompressed sizes, nesting, object counts).
  final PdfLimits limits;

  @override
  PdfStructureSession? start(
    DocumentSource source, {
    Uint8List? bytes,
    String? path,
    String? password,
    OpenOptions options = const OpenOptions(),
  }) {
    if (bytes == null && (path == null || !_readsFiles)) return null;
    final worker = _factory(
      PdfWorkerInput(
        bytes: bytes,
        path: bytes == null ? path : null,
        password: password,
        limits: limits,
        maxBytes: options.maxBytes,
      ),
    );
    return _DartSession(worker);
  }
}

final class _DartSession extends PdfStructureSession {
  _DartSession(this._worker) {
    _structure = _build();
    // The engine decides what an error means; an unattended one must not
    // surface as unhandled.
    _structure.ignore();
  }

  final PdfWorker _worker;
  late final Future<PdfStructure> _structure;
  bool _discarded = false;

  @override
  Future<bool> get looksEncrypted => _worker.mayBeEncrypted;

  @override
  Future<PdfStructure> get structure => _structure;

  Future<PdfStructure> _build() async {
    try {
      final info = await _worker.opened;
      if (_discarded) throw const OperationCancelledException();
      return _DartPdfStructure(_worker, info);
    } catch (_) {
      await _worker.close();
      rethrow;
    }
  }

  @override
  Future<void> discard() async {
    if (_discarded) return;
    _discarded = true;
    await _worker.close();
  }
}

final class _DartPdfStructure extends PdfStructure {
  _DartPdfStructure(this._worker, this._info)
    : pageSizes = List.unmodifiable([
        for (var i = 0; i < _info.pageCount; i++)
          Size(_info.pageSizes[i * 2], _info.pageSizes[i * 2 + 1]),
      ]);

  final PdfWorker _worker;
  final DartPdfOpenResult _info;
  Future<List<OutlineNode>>? _outline;

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.text,
    OfficeCapability.links,
    OfficeCapability.outline,
  };

  @override
  int get pageCount => _info.pageCount;

  @override
  final List<Size> pageSizes;

  @override
  List<String> get labels => _info.labels;

  @override
  bool get isEncrypted => _info.isEncrypted;

  @override
  bool get wasRepaired => _info.wasRepaired;

  @override
  bool get canCopyText => _info.canCopyText;

  @override
  Future<Uint8List> decryptedBytes({
    CancellationToken cancel = CancellationToken.none,
  }) => _worker.decryptedBytes(cancel: cancel);

  @override
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async {
    try {
      return await _worker.text(part, cancel: cancel);
    } on OperationCancelledException {
      if (cancel?.isCancelled ?? false) rethrow;
      return null; // the worker was closed: the document is going away
    } catch (e) {
      debugPrint('DartPdfStructure: text of page $part failed: $e');
      return null;
    }
  }

  @override
  Future<List<PartLink>> loadLinks(int part) async {
    try {
      return await _worker.links(part);
    } catch (e) {
      debugPrint('DartPdfStructure: links of page $part failed: $e');
      return const [];
    }
  }

  @override
  Future<List<OutlineNode>> loadOutline() async {
    final cached = _outline ??= _worker.outline();
    try {
      return await cached;
    } catch (e) {
      debugPrint('DartPdfStructure: outline failed: $e');
      return const [];
    }
  }

  @override
  Future<PartTarget?> resolveNamedTarget(String name) async {
    try {
      return await _worker.resolveNamed(name);
    } catch (e) {
      debugPrint('DartPdfStructure: destination "$name" failed: $e');
      return null;
    }
  }

  @override
  void trimMemory({bool aggressive = false}) => _worker.trimMemory();

  @override
  Future<void> dispose() => _worker.close();
}
