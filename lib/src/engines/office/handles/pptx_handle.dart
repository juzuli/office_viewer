import '../../../api/cancellation.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/parts.dart';
import '../../../api/tiles.dart';
import '../../../format.dart';
import '../extract/text_extractor.dart';
import '../model/part_content.dart';
import '../paint/prepared_part.dart';
import 'handle_base.dart';

/// A PPTX (or legacy PPT) deck: one final [SlideContent] per slide, prepared
/// (native paths and paragraphs) lazily when a tile is requested.
class PptxHandle extends OfficeSuiteHandle {
  PptxHandle({
    required super.zip,
    required super.limits,
    required super.fonts,
    super.warnings,
    required this.slides,
    super.renderer,
    super.format = OfficeFormat.pptx,
  }) : parts = [
         for (var i = 0; i < slides.length; i++)
           PartInfo(
             index: i,
             kind: PartKind.slide,
             size: slides[i].size,
             name: slides[i].name ?? 'Slide ${i + 1}',
           ),
       ];

  final List<SlideContent> slides;

  @override
  final List<PartInfo> parts;

  @override
  Future<ExtractedPart?> extractPart(int index) => DisplayListExtractor.extract(
    partIndex: index,
    display: slides[index].display,
    fonts: fonts,
    shapeLinks: slides[index].links,
  );

  /// The deck as a flat outline: each slide's title (or its name).
  @override
  Future<List<OutlineNode>> loadOutline() async => [
    for (var i = 0; i < slides.length; i++)
      OutlineNode(
        title: slides[i].title ?? slides[i].name ?? 'Slide ${i + 1}',
        target: PartTarget(i),
      ),
  ];

  /// The prepared state of slide [index] if it is cached (tests).
  PreparedPart? preparedPartOrNull(int index) => preparedParts.peek(index);

  @override
  Future<ImageTile> renderPart(
    TileRequest request,
    CancellationToken? cancel,
  ) async {
    final index = request.partIndex;
    final prepared = preparedParts.obtain(
      index,
      () => PreparedPart(slides[index].display, fonts),
    );
    try {
      return await renderer.renderDisplayList(
        prepared: prepared,
        region: request.region,
        scale: request.scale,
        images: images,
        cancel: cancel,
      );
    } finally {
      preparedParts.recharge();
    }
  }
}
