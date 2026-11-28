import 'cancellation.dart';

/// Options for opening a document.
class OpenOptions {
  /// Default [maxBytes] is 50 MB: enough for typical office files on phones.
  const OpenOptions({
    this.password,
    this.maxBytes = defaultMaxBytes,
    this.cancel = CancellationToken.none,
    this.onProgress,
  });

  /// The default for [maxBytes] (50 MB).
  static const int defaultMaxBytes = 50 * 1024 * 1024;

  /// Password for protected documents. Never stored by the library after the
  /// attempt and redacted from [toString].
  final String? password;

  /// Guards against oversized or decompression-bomb inputs. A source larger
  /// than this fails with `ResourceLimitError` before it is read.
  final int maxBytes;

  /// Cancels the open. A cancelled open throws `OperationCancelledException`.
  final CancellationToken cancel;

  /// Reports open progress as a fraction in `0..1`, when the engine can tell.
  final void Function(double fraction)? onProgress;

  OpenOptions copyWith({
    String? password,
    bool clearPassword = false,
    int? maxBytes,
    CancellationToken? cancel,
    void Function(double fraction)? onProgress,
  }) {
    return OpenOptions(
      password: clearPassword ? null : (password ?? this.password),
      maxBytes: maxBytes ?? this.maxBytes,
      cancel: cancel ?? this.cancel,
      onProgress: onProgress ?? this.onProgress,
    );
  }

  @override
  String toString() =>
      'OpenOptions(password: ${password == null ? 'null' : '<redacted>'}, '
      'maxBytes: $maxBytes, cancelled: ${cancel.isCancelled}, '
      'onProgress: ${onProgress == null ? 'null' : 'set'})';
}
