import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../../api/cancellation.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/text.dart';
import '../../../errors.dart';
import '../dartpdf/dart_pdf_document.dart' show PdfLimits;
import 'pdf_worker.dart';
import 'pdf_worker_host.dart';

/// Whether the platform worker reads files itself (it does on native).
const bool pdfWorkerReadsFiles = true;

/// The worker of this platform: a long-lived isolate per document.
PdfWorker createPdfWorker(PdfWorkerInput input) => IsolatePdfWorker(input);

// Messages worker -> main.
const int _kPort = 0; // [0, SendPort]
const int _kProbe = 1; // [1, bool]
const int _kOpened = 2; // [2, DartPdfOpenResult]
const int _kOpenFailed = 3; // [3, error]
const int _kReply = 4; // [4, id, value]
const int _kError = 5; // [5, id, error]

// Messages main -> worker: [id, opIndex, arg, name] for a request, and
// [_cancel, id].
const int _cancel = -1;

/// A [PdfWorker] in its own isolate. The isolate lives as long as the
/// document: it holds the parsed file and its text caches, so the UI isolate
/// never parses a page.
///
/// Only plain data crosses: bytes, `PartText`, links, outline entries,
/// labels, sizes. Errors travel as codes (the `cause` of an error may not be
/// sendable).
final class IsolatePdfWorker implements PdfWorker {
  IsolatePdfWorker(PdfWorkerInput input) {
    _opened.future.ignore();
    unawaited(_start(input));
  }

  final Completer<bool> _probe = Completer<bool>();
  final Completer<DartPdfOpenResult> _opened = Completer<DartPdfOpenResult>();
  final Map<int, Completer<Object?>> _pending = {};
  ReceivePort? _fromWorker;
  RawReceivePort? _onExit;
  Isolate? _isolate;
  SendPort? _commands;
  bool _closed = false;
  int _nextId = 1;

  @override
  Future<bool> get mayBeEncrypted => _probe.future;

  @override
  Future<DartPdfOpenResult> get opened => _opened.future;

  Future<void> _start(PdfWorkerInput input) async {
    try {
      final bytes = input.bytes;
      final init = <Object?>[
        null, // SendPort, set below
        bytes == null ? null : TransferableTypedData.fromList([bytes]),
        input.path,
        input.password,
        input.limits,
        input.maxBytes,
      ];
      final port = ReceivePort();
      _fromWorker = port;
      init[0] = port.sendPort;
      port.listen(_onMessage);
      _onExit = RawReceivePort(_onWorkerExit);
      final isolate = await Isolate.spawn<List<Object?>>(
        _pdfWorkerMain,
        init,
        onExit: _onExit!.sendPort,
        debugName: 'office_viewer.pdf',
      );
      if (_closed) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      _isolate = isolate;
    } catch (e, st) {
      debugPrint('IsolatePdfWorker: spawn failed: $e');
      _fail(
        CorruptDocumentError(
          'Could not start the PDF worker.',
          cause: e,
          stackTrace: st,
        ),
      );
    }
  }

  void _onMessage(Object? message) {
    if (message is! List) return;
    switch (message[0] as int) {
      case _kPort:
        _commands = message[1] as SendPort;
        if (_closed) _commands = null;
      case _kProbe:
        if (!_probe.isCompleted) _probe.complete(message[1] as bool);
      case _kOpened:
        if (!_opened.isCompleted) {
          _opened.complete(message[1] as DartPdfOpenResult);
        }
      case _kOpenFailed:
        if (!_probe.isCompleted) _probe.complete(true);
        if (!_opened.isCompleted) {
          _opened.completeError(
            decodePdfWorkerError((message[1] as List).cast<Object?>()),
          );
        }
      case _kReply:
        _pending.remove(message[1] as int)?.complete(message[2]);
      case _kError:
        _pending
            .remove(message[1] as int)
            ?.completeError(
              decodePdfWorkerError((message[2] as List).cast<Object?>()),
            );
    }
  }

  void _onWorkerExit(Object? _) {
    if (_closed) return;
    debugPrint('IsolatePdfWorker: the PDF worker stopped unexpectedly');
    _fail(const CorruptDocumentError('The PDF worker stopped unexpectedly.'));
  }

  void _fail(Object error) {
    if (!_probe.isCompleted) _probe.complete(true);
    if (!_opened.isCompleted) _opened.completeError(error);
    final pending = _pending.values.toList();
    _pending.clear();
    for (final c in pending) {
      c.completeError(error);
    }
  }

  Future<T> _request<T>(
    PdfWorkerOp op, {
    int arg = 0,
    String? name,
    CancellationToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    if (_closed) throw const OperationCancelledException();
    // Requests wait for the open; its error is theirs.
    await _opened.future;
    cancel?.throwIfCancelled();
    final commands = _commands;
    if (_closed || commands == null) throw const OperationCancelledException();

    final id = _nextId++;
    final done = Completer<Object?>();
    _pending[id] = done;
    void Function()? unlisten;
    if (cancel != null) {
      unlisten = cancel.addListener(() {
        if (_pending.remove(id) == null) return;
        commands.send([_cancel, id]);
        done.completeError(const OperationCancelledException());
      });
    }
    commands.send([id, op.index, arg, name]);
    try {
      return await done.future as T;
    } finally {
      unlisten?.call();
    }
  }

  @override
  Future<PartText> text(int page, {CancellationToken? cancel}) =>
      _request<PartText>(PdfWorkerOp.text, arg: page, cancel: cancel);

  @override
  Future<List<PartLink>> links(int page, {CancellationToken? cancel}) async =>
      (await _request<List<Object?>>(
        PdfWorkerOp.links,
        arg: page,
        cancel: cancel,
      )).cast<PartLink>();

  @override
  Future<List<OutlineNode>> outline({CancellationToken? cancel}) async =>
      (await _request<List<Object?>>(
        PdfWorkerOp.outline,
        cancel: cancel,
      )).cast<OutlineNode>();

  @override
  Future<PartTarget?> resolveNamed(String name, {CancellationToken? cancel}) =>
      _request<PartTarget?>(PdfWorkerOp.named, name: name, cancel: cancel);

  @override
  Future<Uint8List> decryptedBytes({CancellationToken? cancel}) =>
      _request<Uint8List>(PdfWorkerOp.decrypt, cancel: cancel);

  @override
  void trimMemory() {
    if (_closed) return;
    _commands?.send([0, PdfWorkerOp.trim.index, 0, null]);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _commands = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _fromWorker?.close();
    _fromWorker = null;
    _onExit?.close();
    _onExit = null;
    _fail(const OperationCancelledException());
  }
}

/// The isolate entry point. `init` is `[SendPort, TransferableTypedData?,
/// path, password, PdfLimits, maxBytes]`.
void _pdfWorkerMain(List<Object?> init) {
  final main = init[0] as SendPort;
  final commands = ReceivePort();
  main.send([_kPort, commands.sendPort]);

  PdfWorkerHost? host;
  List<Object?>? openError;
  final queue = Queue<List<Object?>>();
  final cancelled = <int>{};
  var pumping = false;
  var opening = true;

  Future<void> pump() async {
    if (pumping || opening) return;
    pumping = true;
    try {
      while (queue.isNotEmpty) {
        // A turn of the event loop: cancels already in the port get in first.
        await Future<void>.delayed(Duration.zero);
        if (queue.isEmpty) break;
        final r = queue.removeFirst();
        final id = r[0] as int;
        if (cancelled.remove(id)) continue;
        final op = PdfWorkerOp.values[r[1] as int];
        final h = host;
        if (h == null) {
          if (id != 0) main.send([_kError, id, openError]);
          continue;
        }
        try {
          final value = h.handle(op, arg: r[2] as int, name: r[3] as String?);
          if (id != 0) main.send([_kReply, id, value]);
        } catch (e, st) {
          if (id != 0) main.send([_kError, id, encodePdfWorkerError(e, st)]);
        }
      }
    } finally {
      pumping = false;
    }
  }

  commands.listen((Object? m) {
    final r = (m as List).cast<Object?>();
    if (r[0] == _cancel) {
      final id = r[1] as int;
      if (queue.any((q) => q[0] == id)) cancelled.add(id);
      return;
    }
    queue.add(r);
    unawaited(pump());
  });

  // Open after the listener is attached; requests that arrive meanwhile wait.
  Future<void>(() {
    try {
      final input = _readInput(init);
      final bytes = input.$2;
      main.send([_kProbe, pdfMentionsEncrypt(bytes)]);
      host = PdfWorkerHost.open(input.$1, bytes);
      main.send([_kOpened, host!.describe()]);
    } catch (e, st) {
      openError = encodePdfWorkerError(e, st);
      main.send([_kProbe, true]);
      main.send([_kOpenFailed, openError]);
    } finally {
      opening = false;
      unawaited(pump());
    }
  });
}

(PdfWorkerInput, Uint8List) _readInput(List<Object?> init) {
  final transferred = init[1] as TransferableTypedData?;
  final path = init[2] as String?;
  final maxBytes = init[5] as int?;
  final Uint8List bytes;
  if (transferred != null) {
    bytes = transferred.materialize().asUint8List();
    if (maxBytes != null && bytes.length > maxBytes) {
      throw ResourceLimitError(
        'Document exceeds maxBytes (${bytes.length} > $maxBytes).',
        limit: 'maxBytes',
        actual: bytes.length,
        max: maxBytes,
      );
    }
  } else {
    final file = File(path!);
    try {
      final length = file.lengthSync();
      if (maxBytes != null && length > maxBytes) {
        throw ResourceLimitError(
          'Document exceeds maxBytes ($length > $maxBytes).',
          limit: 'maxBytes',
          actual: length,
          max: maxBytes,
        );
      }
      bytes = file.readAsBytesSync();
    } on FileSystemException catch (e, st) {
      throw CorruptDocumentError(
        'The PDF could not be read: ${e.message}',
        cause: e,
        stackTrace: st,
      );
    }
  }
  return (
    PdfWorkerInput(
      bytes: bytes,
      password: init[3] as String?,
      limits: init[4]! as PdfLimits,
      maxBytes: maxBytes,
    ),
    bytes,
  );
}
