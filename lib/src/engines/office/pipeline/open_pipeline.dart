import 'dart:typed_data';

import '../../../api/open_options.dart';
import '../../../errors.dart';
import '../../../format.dart';
import '../../../io/source_reader.dart';
import '../../../source.dart';
import '../container/cfb_reader.dart';
import '../container/sniff.dart';
import '../container/zip_index.dart';
import '../fonts/font_families.dart';
import '../limits.dart';
import '../model/display_list.dart';
import '../model/part_content.dart';
import '../ooxml/docx/docx_model.dart';
import '../ooxml/docx/docx_parser.dart';
import '../legacy/doc/doc_to_ir.dart';
import '../legacy/ppt/ppt_media.dart';
import '../legacy/ppt/ppt_reader.dart';
import '../legacy/ppt/ppt_to_ir.dart';
import '../legacy/xls/xls_to_ir.dart';
import '../ooxml/opc/encrypted_detector.dart';
import '../ooxml/opc/package_reader.dart';
import '../ooxml/pptx/pptx_inheritance.dart';
import '../ooxml/pptx/pptx_ir.dart';
import '../ooxml/pptx/pptx_layout.dart';
import '../ooxml/pptx/pptx_parser.dart';
import '../ooxml/theme/theme.dart';
import '../ooxml/xlsx/cell_ref.dart';
import '../ooxml/xlsx/xlsx_models.dart';
import '../ooxml/xlsx/xlsx_parser.dart';
import '../ooxml/xlsx/xlsx_sheet_index.dart';
import '../model/text_block.dart';

/// What the worker needs to open one document. Plain sendable data.
class OpenJob {
  const OpenJob({
    required this.source,
    required this.limits,
    required this.maxBytes,
    this.hasPassword = false,
  });

  final DocumentSource source;
  final ResourceLimits limits;
  final int maxBytes;
  final bool hasPassword;
}

/// The worker's answer: either an [OpenSuccess] or an [OpenFailure]. Failures
/// are data (the typed `OfficeError`s are rebuilt on the UI isolate), so no
/// exception has to cross the isolate boundary.
sealed class OpenOutcome {
  const OpenOutcome();
}

/// Everything the UI isolate needs, **sendable only**: the zip index (bytes +
/// central directory, for lazy image reads), per-format content, the font
/// families the document uses and parser warnings.
class OpenSuccess extends OpenOutcome {
  const OpenSuccess({
    required this.format,
    required this.zip,
    required this.families,
    required this.warnings,
    this.slides,
    this.sheets,
    this.docx,
  });

  final OfficeFormat format;
  final ZipIndex zip;

  /// Font families the document needs (bundled family names).
  final Set<String> families;
  final List<String> warnings;

  /// PPTX: one final [SlideContent] per slide.
  final List<SlideContent>? slides;

  /// XLSX: one indexed sheet per visible worksheet.
  final List<SheetContent>? sheets;

  /// DOCX: the document IR; the UI isolate paginates it progressively.
  final DocxDocument? docx;
}

class OpenFailure extends OpenOutcome {
  const OpenFailure(
    this.kind,
    this.message, {
    this.limit,
    this.actual,
    this.max,
    this.actualFormat,
  });

  /// `corrupt`, `limit`, `unsupported`, `encryptionUnsupported`, `mismatch`,
  /// `password`, `unavailable` or `unexpected`.
  final String kind;
  final String message;
  final String? limit;
  final num? actual;
  final num? max;
  final OfficeFormat? actualFormat;

  OfficeError toError() {
    switch (kind) {
      case 'limit':
        return ResourceLimitError(
          message,
          limit: limit,
          actual: actual,
          max: max,
        );
      case 'unsupported':
        return UnsupportedFormatError(message);
      case 'encryptionUnsupported':
        return EncryptionUnsupportedError(message);
      case 'mismatch':
        return FormatMismatchError(
          message,
          actual: actualFormat ?? OfficeFormat.unknown,
        );
      case 'password':
        return const PasswordRequiredError();
      case 'unavailable':
        return EngineUnavailableError(message);
      case 'corrupt':
      default:
        return CorruptDocumentError(message);
    }
  }
}

/// The worker entry point: read, sniff, index the zip once, parse, and build
/// the sendable content. Runs under `runOffUiIsolate`.
Future<OpenOutcome> runOpenPipeline(OpenJob job) async {
  try {
    return await _open(job);
  } on ResourceLimitError catch (e) {
    return OpenFailure(
      'limit',
      e.message,
      limit: e.limit,
      actual: e.actual,
      max: e.max,
    );
  } on FormatMismatchError catch (e) {
    return OpenFailure('mismatch', e.message, actualFormat: e.actual);
  } on EncryptionUnsupportedError catch (e) {
    return OpenFailure('encryptionUnsupported', e.message);
  } on UnsupportedFormatError catch (e) {
    return OpenFailure('unsupported', e.message);
  } on PasswordRequiredError {
    return const OpenFailure('password', 'Document is password protected.');
  } on EngineUnavailableError catch (e) {
    return OpenFailure('unavailable', e.message);
  } on CorruptDocumentError catch (e) {
    return OpenFailure('corrupt', e.message);
  } on OfficeError catch (e) {
    return OpenFailure('unexpected', e.message);
  } catch (e) {
    return OpenFailure('corrupt', 'Office engine open failed: $e');
  }
}

Future<OpenOutcome> _open(OpenJob job) async {
  final bytes = await readSourceBytes(
    job.source,
    options: OpenOptions(maxBytes: job.maxBytes),
  );

  switch (sniffContainer(bytes)) {
    case FileContainer.cfb:
      return _openCfb(bytes, job);
    case FileContainer.zip:
      break;
    case FileContainer.text:
    case FileContainer.unknown:
      return const OpenFailure('corrupt', 'Invalid ZIP package.');
  }

  // The zip is read exactly once: the central directory only.
  final zip = ZipIndex.parse(bytes, limits: job.limits, maxBytes: job.maxBytes);
  if (detectZipEncryption(zip).encrypted) {
    return job.hasPassword
        ? const OpenFailure(
            'encryptionUnsupported',
            'Password-protected Office documents are not supported yet.',
          )
        : const OpenFailure('password', 'Document is password protected.');
  }

  final package = PackageReader.fromIndex(zip);
  final format = _sniffFormat(package, job.source.fileName);
  if (format == null) {
    return const OpenFailure(
      'unsupported',
      'Not a supported OOXML package (DOCX/XLSX/PPTX).',
    );
  }

  switch (format) {
    case OfficeFormat.xlsx:
      return _buildXlsx(package, zip);
    case OfficeFormat.pptx:
      return await _buildPptx(package, zip);
    case OfficeFormat.docx:
      return _buildDocx(package, zip);
    default:
      return const OpenFailure('unsupported', 'Unsupported format.');
  }
}

/// A compound file: password-protected OOXML, IRM, or a legacy binary
/// document, told apart by its stream names ([sniffCfb]).
OpenOutcome _openCfb(Uint8List bytes, OpenJob job) {
  final cfb = CfbReader.parse(bytes, limits: job.limits);
  switch (cfb.kind) {
    case CfbKind.encryptedOoxml:
      return job.hasPassword
          ? const OpenFailure(
              'encryptionUnsupported',
              'Password-protected Office documents are not supported yet.',
            )
          : const OpenFailure('password', 'Document is password protected.');
    case CfbKind.rightsManaged:
      return const OpenFailure(
        'encryptionUnsupported',
        'Rights-managed (IRM) Office documents are not supported.',
      );
    case CfbKind.excel97:
      final workbook = XlsReader(limits: job.limits).readCfb(cfb);
      return _buildXlsxFrom(
        workbook,
        ZipIndex.empty(limits: job.limits),
        OfficeFormat.xls,
      );
    case CfbKind.word97:
      final doc = DocReader(limits: job.limits).readCfb(cfb);
      final images = doc.imageZip();
      return _buildDocxFrom(
        doc.document,
        images == null
            ? ZipIndex.empty(limits: job.limits)
            : ZipIndex.parse(images, limits: job.limits),
        OfficeFormat.doc,
      );
    case CfbKind.powerPoint97:
      final ppt = PptReader(limits: job.limits).readCfb(cfb);
      final conv = pptToIr(ppt);
      return _buildPptxFrom(
        conv.document,
        mediaZipIndex(conv.media, limits: job.limits),
        OfficeFormat.ppt,
      );
    case CfbKind.unknown:
      return const OpenFailure(
        'unsupported',
        'Unrecognised compound file (not a Word, Excel or PowerPoint '
            'document).',
      );
  }
}

OfficeFormat? _sniffFormat(PackageReader package, String? fileName) {
  final ct = package.contentTypes;
  if (ct.hasMainPartType('wordprocessingml')) return OfficeFormat.docx;
  if (ct.hasMainPartType('spreadsheetml')) return OfficeFormat.xlsx;
  if (ct.hasMainPartType('presentationml')) return OfficeFormat.pptx;
  final fromName = OfficeFormat.fromName(fileName);
  if (fromName == OfficeFormat.docx ||
      fromName == OfficeFormat.xlsx ||
      fromName == OfficeFormat.pptx) {
    return fromName;
  }
  return null;
}

OpenSuccess _buildXlsx(PackageReader package, ZipIndex zip) =>
    _buildXlsxFrom(const XlsxParser().parse(package), zip, OfficeFormat.xlsx);

/// Turns a parsed spreadsheet IR (OOXML or legacy XLS) into sendable sheet
/// content.
OpenSuccess _buildXlsxFrom(
  XlsxWorkbook workbook,
  ZipIndex zip,
  OfficeFormat format,
) {
  final sheets = <SheetContent>[];
  final families = <String>{};
  var charts = false;
  if (workbook.sheets.isEmpty) {
    const blank = XlsxSheet(
      index: 0,
      name: 'Sheet1',
      partPath: '',
      usedRange: CellRange(minCol: 0, minRow: 0, maxCol: 0, maxRow: 0),
      cells: {},
      merges: [],
      columnWidths: [],
      rowHeights: [],
    );
    sheets.add(SheetContent(XlsxSheetIndex.build(blank, workbook)));
  } else {
    for (final sheet in workbook.sheets) {
      sheets.add(SheetContent(XlsxSheetIndex.build(sheet, workbook)));
    }
  }
  for (final s in sheets) {
    for (final st in s.sheet.styles) {
      families.add(st.fontFamily);
    }
    charts |= s.sheet.charts.isNotEmpty;
  }
  if (charts || families.isEmpty) families.add(BundledFonts.sans);
  return OpenSuccess(
    format: format,
    zip: zip,
    families: families,
    warnings: workbook.warnings,
    sheets: sheets,
  );
}

Future<OpenSuccess> _buildPptx(PackageReader package, ZipIndex zip) async =>
    _buildPptxFrom(
      await const PptxParser().parse(package),
      zip,
      OfficeFormat.pptx,
    );

/// Turns a parsed deck IR (OOXML or legacy PPT) into sendable slide content.
OpenSuccess _buildPptxFrom(
  PptxDocument doc,
  ZipIndex zip,
  OfficeFormat format,
) {
  final themeXml = doc.theme.themeXml;
  final theme = OfficeTheme(
    colorScheme: themeXml != null
        ? ThemeColorScheme.parse(themeXml)
        : ThemeColorScheme.defaults,
    fontScheme: themeXml != null
        ? ThemeFontScheme.parse(themeXml)
        : ThemeFontScheme.defaults,
  );
  final slides = <SlideContent>[];
  if (doc.slides.isEmpty) {
    slides.add(SlideContent(display: DisplayList.blankWhite(doc.slideSize)));
  } else {
    const inheritance = PptxInheritance();
    const layout = PptxLayout();
    for (final raw in doc.slides) {
      // Inheritance is merged exactly once per slide, here in the worker.
      final merged = inheritance.merge(raw);
      slides.add(layout.layout(merged, theme, applyInheritance: false));
    }
  }
  final families = <String>{};
  for (final s in slides) {
    for (final op in s.display.flat) {
      if (op is TextOp) {
        _addFamilies(families, op.block);
      } else if (op is ChartOp) {
        families.add(BundledFonts.sans);
      }
    }
  }
  if (families.isEmpty) families.add(BundledFonts.sans);
  return OpenSuccess(
    format: format,
    zip: zip,
    families: families,
    warnings: doc.warnings,
    slides: slides,
  );
}

void _addFamilies(Set<String> out, TextBlock block) {
  for (final p in block.paras) {
    for (final r in p.runs) {
      out.add(BundledFonts.resolve(r.style.fontFamily));
    }
    final m = p.marker;
    if (m != null) out.add(BundledFonts.resolve(m.style.fontFamily));
  }
}

OpenSuccess _buildDocx(PackageReader package, ZipIndex zip) =>
    _buildDocxFrom(const DocxParser().parse(package), zip, OfficeFormat.docx);

/// Turns a document IR (OOXML or legacy DOC) into the DOCX open result.
OpenSuccess _buildDocxFrom(
  DocxDocument doc,
  ZipIndex zip,
  OfficeFormat format,
) {
  final families = <String>{};
  void runs(List<DocBodyBlock> blocks) {
    for (final b in blocks) {
      switch (b) {
        case DocParagraph():
          for (final r in b.runs) {
            families.add(BundledFonts.resolve(r.style.fontFamily));
            if (r.chart != null) families.add(BundledFonts.sans);
          }
        case DocTable():
          for (final row in b.rows) {
            for (final c in row.cells) {
              runs(c.blocks);
            }
          }
        case DocSectionBreak():
          break;
      }
    }
  }

  runs(doc.body);
  for (final h in doc.headers.values) {
    runs(h.blocks);
  }
  for (final f in doc.footers.values) {
    runs(f.blocks);
  }
  for (final f in doc.footnotes) {
    runs(f.blocks);
  }
  if (families.isEmpty) families.add(BundledFonts.sans);
  return OpenSuccess(
    format: format,
    zip: zip,
    families: families,
    warnings: doc.warnings,
    docx: doc,
  );
}

/// Typed-data helper for tests that build a job from raw bytes.
OpenJob jobForBytes(
  Uint8List bytes, {
  String? fileName,
  ResourceLimits limits = ResourceLimits.defaults,
  int maxBytes = OpenOptions.defaultMaxBytes,
}) => OpenJob(
  source: DocumentSource.bytes(bytes, fileName: fileName),
  limits: limits,
  maxBytes: maxBytes,
);
