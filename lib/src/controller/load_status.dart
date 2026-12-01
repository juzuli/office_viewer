import '../api/handle.dart';
import '../errors.dart';

/// A coarse, enum view of [OfficeLoadStatus] for hosts that only branch on
/// the phase.
enum OfficeLoadState { idle, loading, passwordNeeded, ready, failed }

/// Where a document is in its life cycle. Listen to
/// `OfficeDocumentController.statusListenable` and switch exhaustively:
///
/// ```dart
/// switch (status) {
///   case LoadIdle(): ...
///   case LoadLoading(:final progress): ...
///   case LoadPasswordNeeded(:final previousAttemptFailed): ...
///   case LoadReady(:final handle): ...
///   case LoadFailed(:final error): ...
/// }
/// ```
sealed class OfficeLoadStatus {
  const OfficeLoadStatus();

  /// The coarse phase.
  OfficeLoadState get state;
}

/// Nothing is loaded.
final class LoadIdle extends OfficeLoadStatus {
  const LoadIdle();
  @override
  OfficeLoadState get state => OfficeLoadState.idle;
}

/// A document is opening.
final class LoadLoading extends OfficeLoadStatus {
  const LoadLoading({this.progress});

  /// Fraction in `0..1` when the engine reports it, else null.
  final double? progress;

  @override
  OfficeLoadState get state => OfficeLoadState.loading;
}

/// The document is password protected: call
/// `OfficeDocumentController.unlock` with the password.
final class LoadPasswordNeeded extends OfficeLoadStatus {
  const LoadPasswordNeeded({
    required this.previousAttemptFailed,
    required this.attempts,
    required this.error,
  });

  /// True when a password was already tried and rejected.
  final bool previousAttemptFailed;

  /// How many passwords have been tried so far.
  final int attempts;

  /// The error the engine reported.
  final PasswordRequiredError error;

  @override
  OfficeLoadState get state => OfficeLoadState.passwordNeeded;
}

/// The document is open.
final class LoadReady extends OfficeLoadStatus {
  const LoadReady(this.handle);
  final OfficeDocumentHandle handle;

  @override
  OfficeLoadState get state => OfficeLoadState.ready;
}

/// Opening failed.
final class LoadFailed extends OfficeLoadStatus {
  const LoadFailed(this.error);
  final OfficeError error;

  @override
  OfficeLoadState get state => OfficeLoadState.failed;
}
