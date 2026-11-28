import 'dart:ui' show Size;

import '../extract/text_extractor.dart' show ShapeLink;
import '../ooxml/xlsx/xlsx_sheet_index.dart';
import 'display_list.dart';

/// What the engine knows about one part (page, slide or sheet), as sendable
/// data. The UI isolate prepares it lazily (`PreparedPart`) when a tile is
/// requested; nothing is laid out at open.
sealed class PartContent {
  const PartContent();

  Size get size;
}

/// A laid-out slide: final at open (inheritance merged, preset geometry as
/// `PathData`, text as unlaid-out `TextBlock`s, charts as parsed models).
class SlideContent extends PartContent {
  const SlideContent({
    required this.display,
    this.name,
    this.title,
    this.links = const [],
  });

  final DisplayList display;
  final String? name;

  /// The text of the slide's title placeholder, for the outline.
  final String? title;

  /// Hyperlinks over whole shapes (run-level links are in the text blocks).
  final List<ShapeLink> links;

  @override
  Size get size => display.size;
}

/// One DOCX page produced by the paginator. [ops] grows only while the page
/// is being filled and may be patched once by the finalize pass (`NUMPAGES`),
/// which bumps [revision].
class PageContent extends PartContent {
  PageContent({required this.size, required this.index});

  @override
  final Size size;
  final int index;
  final List<DisplayOp> ops = [];
  int revision = 0;

  DisplayList get display => DisplayList(ops: ops, size: size);
}

/// A worksheet, painted tile by tile from its [XlsxSheetIndex].
class SheetContent extends PartContent {
  const SheetContent(this.sheet);

  final XlsxSheetIndex sheet;

  @override
  Size get size => sheet.size;
}
