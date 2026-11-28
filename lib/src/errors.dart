import 'format.dart';

/// Typed failures. Documents are untrusted input, so callers get a reason
/// they can act on instead of a string.
///
/// Every error keeps the [cause] and [stackTrace] of the failure it wraps, if
/// there was one. Cancellation is not an error: see
/// `OperationCancelledException`.
sealed class OfficeError implements Exception {
  const OfficeError(this.message, {this.cause, this.stackTrace});

  final String message;

  /// The underlying exception or error, when this wraps one.
  final Object? cause;

  /// Where [cause] was thrown.
  final StackTrace? stackTrace;

  @override
  String toString() => '$runtimeType: $message';
}

/// The format (or a feature of it) is not supported. Also the base type of
/// [EncryptionUnsupportedError] and [FormatMismatchError].
class UnsupportedFormatError extends OfficeError {
  const UnsupportedFormatError(super.message, {super.cause, super.stackTrace});
}

/// The document uses encryption this library cannot handle: IRM/DRM, PDF
/// public-key security or an unknown security handler.
class EncryptionUnsupportedError extends UnsupportedFormatError {
  const EncryptionUnsupportedError(
    super.message, {
    super.cause,
    super.stackTrace,
  });
}

/// An engine found that the content is not the format it was asked to open.
/// The registry re-dispatches once to an engine that supports [actual].
class FormatMismatchError extends UnsupportedFormatError {
  const FormatMismatchError(
    super.message, {
    required this.actual,
    super.cause,
    super.stackTrace,
  });

  /// What the content really is.
  final OfficeFormat actual;
}

/// The document needs a password and none was given.
class PasswordRequiredError extends OfficeError {
  /// [message] is optional so an engine can say more.
  const PasswordRequiredError([
    super.message = 'Document is password protected.',
  ]);
}

/// A password was given but it does not open the document.
class IncorrectPasswordError extends PasswordRequiredError {
  const IncorrectPasswordError([super.message = 'The password is incorrect.']);
}

/// The file is damaged, empty, missing or not what it claims to be.
class CorruptDocumentError extends OfficeError {
  const CorruptDocumentError(super.message, {super.cause, super.stackTrace});
}

/// A hard cap was exceeded (file size, decompressed size, nesting, ...).
class ResourceLimitError extends OfficeError {
  const ResourceLimitError(
    super.message, {
    this.limit,
    this.actual,
    this.max,
    super.cause,
    super.stackTrace,
  });

  /// Name of the limit, e.g. `maxBytes`.
  final String? limit;

  /// The measured value that breached it.
  final num? actual;

  /// The configured maximum.
  final num? max;
}

/// No engine can run: nothing is registered, the platform lacks a renderer,
/// or a permission was denied.
class EngineUnavailableError extends OfficeError {
  const EngineUnavailableError(super.message, {super.cause, super.stackTrace});
}

/// An engine threw something that is not an [OfficeError]. Keeps the foreign
/// exception and its stack so it can still be diagnosed.
class UnexpectedEngineError extends OfficeError {
  UnexpectedEngineError(Object error, StackTrace stack, {String? engineId})
    : super(
        '${engineId == null ? '' : '[$engineId] '}'
        '${error.runtimeType}: $error',
        cause: error,
        stackTrace: stack,
      );
}
