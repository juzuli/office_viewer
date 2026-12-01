import 'pdf_worker.dart';
import 'pdf_worker_inline.dart';

/// The web has no isolates and no file paths: the worker is inline and takes
/// bytes.
const bool pdfWorkerReadsFiles = false;

PdfWorker createPdfWorker(PdfWorkerInput input) => InlinePdfWorker(input);
