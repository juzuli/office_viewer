/// Dev-only oracle: converts legacy DOC/XLS/PPT to OOXML with the Office Oxide
/// native library, to produce reference output for the pure-Dart legacy
/// readers' parity tests. Never shipped with `office_viewer`.
library;

export 'src/bindings.dart' show OfficeOxideBindings, OfficeOxideFfiException;
export 'src/docx_dump.dart' show dumpDocx;
export 'src/legacy_converter.dart'
    show LegacyConvertException, LegacyConverter, LegacyFormat;
export 'src/xlsx_dump.dart' show dumpXlsx;
export 'src/pptx_dump.dart' show dumpPptx;
