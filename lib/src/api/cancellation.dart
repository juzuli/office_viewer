import 'dart:async';

/// Thrown by cancellable operations when their [CancellationToken] fires.
///
/// Deliberately **not** an `OfficeError`: cancellation is a control-flow
/// signal the caller asked for, not a failure of the document. Engines throw
/// it from `open`, `renderTile`, `loadText` and similar; the controller and
/// registry swallow it for superseded work.
final class OperationCancelledException implements Exception {
  const OperationCancelledException([this.reason]);

  /// Optional human-readable reason, for logs.
  final Object? reason;

  @override
  String toString() => reason == null
      ? 'OperationCancelledException'
      : 'OperationCancelledException: $reason';
}

/// The read side of a cancellation: passed to long-running operations, which
/// poll [isCancelled] / call [throwIfCancelled], or react to [whenCancelled]
/// and [addListener].
final class CancellationToken {
  CancellationToken._(this._source);

  const CancellationToken._none() : _source = null;

  /// A token that never fires. The default for optional `cancel` parameters.
  static const CancellationToken none = CancellationToken._none();

  final CancellationSource? _source;

  /// Whether the owning [CancellationSource] was cancelled.
  bool get isCancelled => _source?.isCancelled ?? false;

  /// Throws [OperationCancelledException] when [isCancelled].
  void throwIfCancelled() {
    final s = _source;
    if (s != null && s.isCancelled) {
      throw OperationCancelledException(s._reason);
    }
  }

  /// Completes (with no error) once the token is cancelled. Never completes
  /// for [none].
  Future<void> get whenCancelled =>
      _source == null ? _neverCompletes : _source._completer.future;

  static final Future<void> _neverCompletes = Completer<void>().future;

  /// Calls [callback] once when the token is cancelled (immediately, in a
  /// microtask, if it already is). Returns a function that unregisters the
  /// callback.
  void Function() addListener(void Function() callback) {
    final s = _source;
    if (s == null) return () {};
    if (s.isCancelled) {
      scheduleMicrotask(callback);
      return () {};
    }
    s._listeners.add(callback);
    return () => s._listeners.remove(callback);
  }
}

/// The write side of a cancellation. Create one per cancellable operation,
/// hand its [token] to the operation and call [cancel] to stop it.
final class CancellationSource {
  CancellationSource();

  /// A source that is cancelled as soon as [parent] is, and can also be
  /// cancelled on its own.
  factory CancellationSource.linked(CancellationToken parent) {
    final s = CancellationSource();
    if (parent.isCancelled) {
      s.cancel(parent._source?._reason);
    } else {
      final remove = parent.addListener(() => s.cancel());
      s._completer.future.whenComplete(remove);
    }
    return s;
  }

  final Completer<void> _completer = Completer<void>();
  final List<void Function()> _listeners = [];
  Object? _reason;
  bool _cancelled = false;
  CancellationToken? _token;

  /// The token to pass to the operation.
  CancellationToken get token => _token ??= CancellationToken._(this);

  bool get isCancelled => _cancelled;

  /// Cancels the operation. Idempotent. Listener errors are not propagated.
  void cancel([Object? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    _completer.complete();
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final l in listeners) {
      try {
        l();
      } catch (_) {
        // A misbehaving listener must not stop the others.
      }
    }
  }
}
