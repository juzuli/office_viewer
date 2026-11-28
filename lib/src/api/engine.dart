import '../format.dart';
import '../source.dart';
import 'handle.dart';
import 'open_options.dart';

/// A rendering backend for one or more [OfficeFormat]s.
///
/// Extend this class (do not implement it) so that members added in later
/// 0.1.x releases get defaults. The built-in engines (PDF, Office) and custom
/// engines all extend it. Engines never touch `dart:io` or switch on
/// [DocumentSource]: they use the helpers in `engine_support.dart`.
abstract class OfficeEngine {
  /// A short stable identifier, e.g. `pdf`.
  String get id;

  /// The formats this engine can open.
  Set<OfficeFormat> get formats;

  /// False when the engine cannot work on this platform or right now (for
  /// example no PDF renderer on Linux). Unavailable engines are skipped.
  bool get isAvailable => true;

  /// Why [isAvailable] is false, in a sentence for the user. The registry
  /// reports it as an `EngineUnavailableError` when a document needs this
  /// engine and no other one can open it.
  String? get unavailableReason => null;

  /// Whether this engine opens [format].
  bool supports(OfficeFormat format) => isAvailable && formats.contains(format);

  /// Preloads what the first [open] needs (fonts, native backends). Optional.
  Future<void> warmUp() async {}

  /// Opens [source].
  ///
  /// Throws a subtype of `OfficeError` for document problems,
  /// `FormatMismatchError` when the content is a different format (the
  /// registry then re-dispatches once), and `OperationCancelledException`
  /// when `options.cancel` fires.
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  });
}
