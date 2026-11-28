import '../api/engine.dart';
import 'office/office_engine.dart';
import 'pdf/pdfrx_adapter.dart';

/// The engines every registry starts with, in priority order.
///
/// PDF first so Office engines never see a PDF; the Office engine claims
/// DOCX/XLSX/PPTX (and, in later phases, legacy and text formats).
List<OfficeEngine> builtInEngines() => [PdfEngine(), OfficeSuiteEngine()];
