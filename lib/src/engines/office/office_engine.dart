import 'dart:async';

import '../../api/cancellation.dart';
import '../../api/engine.dart';
import '../../api/handle.dart';
import '../../api/open_options.dart';
import '../../errors.dart';
import '../../format.dart';
import '../../source.dart';
import '../../support/isolate_runner.dart';
import 'fonts/font_families.dart';
import 'fonts/font_registry.dart';
import 'container/cfb_reader.dart';
import 'handles/docx_handle.dart';
import 'handles/pptx_handle.dart';
import 'handles/xlsx_handle.dart';
import 'limits.dart';
import 'pipeline/open_pipeline.dart';

/// The built-in engine for Office documents: DOCX, XLSX, PPTX, the legacy
/// XLS, DOC and PPT, OpenDocument text, spreadsheets and presentations, and
/// the text formats CSV/TSV and TXT (pure Dart, no native code).
///
/// Compound files (legacy binary and encrypted OOXML) are routed by their
/// content ([CfbReader]/[sniffCfb]), not by the file extension: an Excel 97
/// workbook opens as XLS, a Word document as DOC and a PowerPoint 97-2003
/// file as PPT whatever they are called; a compound file this engine can't read
/// is a [FormatMismatchError] or a typed unsupported/encryption error.
///
/// `open` reads the source, sniffs it, indexes the zip once and parses to the
/// IR inside a worker isolate ([runOffUiIsolate]); only sendable data comes
/// back. PPTX and XLSX parts are final at that point and are laid out lazily
/// when a tile is requested. DOCX is paginated progressively on the UI
/// isolate in 4 ms slices (the handle publishes pages as they complete).
/// Tiles are returned as `ImageTile`s.
class OfficeSuiteEngine extends OfficeEngine {
  OfficeSuiteEngine({
    this.limits = ResourceLimits.defaults,
    FontRegistry? fonts,
  }) : fonts = fonts ?? FontRegistry.instance;

  final ResourceLimits limits;
  final FontRegistry fonts;

  @override
  String get id => 'office';

  @override
  Set<OfficeFormat> get formats => const {
    OfficeFormat.docx,
    OfficeFormat.xlsx,
    OfficeFormat.pptx,
    OfficeFormat.xls,
    OfficeFormat.doc,
    OfficeFormat.ppt,
    OfficeFormat.csv,
    OfficeFormat.txt,
    OfficeFormat.odt,
    OfficeFormat.ods,
    OfficeFormat.odp,
  };

  /// Pure Dart: available on every platform, the web included (where parsing
  /// runs inline with yields, see [runOffUiIsolate]).
  @override
  bool get isAvailable => true;

  /// Preloads the default family only; the rest load lazily, per document.
  @override
  Future<void> warmUp() => fonts.ensureFamilies(const [BundledFonts.sans]);

  @override
  Future<OfficeDocumentHandle> open(
    DocumentSource source, {
    OpenOptions options = const OpenOptions(),
  }) async {
    options.cancel.throwIfCancelled();
    // Start loading the default family while the worker parses.
    final early = fonts.ensureFamilies(const [BundledFonts.sans]);
    try {
      options.onProgress?.call(0.05);
      final job = OpenJob(
        source: source,
        limits: limits,
        maxBytes: options.maxBytes,
        password: options.password,
      );
      final outcome = await runOffUiIsolate<OpenOutcome>(
        () => runOpenPipeline(job),
        cancel: options.cancel,
      );
      options.onProgress?.call(0.7);
      switch (outcome) {
        case OpenFailure():
          throw outcome.toError();
        case OpenSuccess():
          // Register only the families this document needs.
          await Future.wait([early, fonts.ensureFamilies(outcome.families)]);
          options.cancel.throwIfCancelled();
          final handle = await _handleFor(outcome);
          options.onProgress?.call(1);
          return handle;
      }
    } on OfficeError {
      rethrow;
    } on OperationCancelledException {
      rethrow;
    } catch (e, st) {
      throw CorruptDocumentError(
        'Office engine open failed: $e',
        cause: e,
        stackTrace: st,
      );
    }
  }

  Future<OfficeDocumentHandle> _handleFor(OpenSuccess r) async {
    switch (r.format) {
      case OfficeFormat.pptx:
      case OfficeFormat.ppt:
      case OfficeFormat.odp:
        return PptxHandle(
          format: r.format,
          zip: r.zip,
          limits: limits,
          fonts: fonts,
          warnings: r.warnings,
          slides: r.slides!,
        );
      case OfficeFormat.xlsx:
      case OfficeFormat.xls:
      case OfficeFormat.ods:
      case OfficeFormat.csv:
        return XlsxHandle(
          format: r.format,
          zip: r.zip,
          limits: limits,
          fonts: fonts,
          warnings: r.warnings,
          sheets: r.sheets!,
        );
      case OfficeFormat.docx:
      case OfficeFormat.doc:
      case OfficeFormat.odt:
      case OfficeFormat.txt:
        final handle = DocxHandle(
          format: r.format,
          zip: r.zip,
          limits: limits,
          fonts: fonts,
          warnings: r.warnings,
          document: r.docx!,
        )..start();
        // The first page is published after the first slice that completes
        // one; the rest follows through `partsUpdates`.
        await handle.firstPartsReady;
        return handle;
      default:
        throw const UnsupportedFormatError('Unsupported format.');
    }
  }
}
