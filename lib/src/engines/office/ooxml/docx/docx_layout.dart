import '../../fonts/font_registry.dart';
import '../../model/display_list.dart';
import 'docx_model.dart';
import 'docx_paginator.dart';

/// Paginates a whole [DocxDocument] at once.
///
/// A run-to-completion wrapper over [DocxPaginator] for tests and tools; the
/// engine drives the paginator in time-sliced steps instead. Needs the UI
/// isolate (text is measured with real paragraphs).
class DocxLayout {
  const DocxLayout({this.fonts});

  final FontRegistry? fonts;

  List<DisplayList> layout(DocxDocument doc) {
    final paginator = DocxPaginator(doc, fonts ?? FontRegistry.instance)
      ..runToCompletion();
    return [for (final p in paginator.pages) p.display];
  }
}
