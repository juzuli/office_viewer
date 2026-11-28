/// View PDF and Office documents in Flutter: one package, no setup.
///
/// ```dart
/// final controller = OfficeDocumentController();
/// // in build():  OfficeDocumentView(controller: controller)
/// await controller.load(DocumentSource.file(path));
/// ```
///
/// Custom-engine authors also import `package:office_viewer/engine_support.dart`;
/// host tests import `package:office_viewer/testing.dart`.
library;

export 'src/api/cancellation.dart';
export 'src/api/engine.dart';
export 'src/api/handle.dart';
export 'src/api/links.dart';
export 'src/api/open_options.dart';
export 'src/api/outline.dart';
export 'src/api/parts.dart';
export 'src/api/search.dart';
export 'src/api/text.dart';
export 'src/api/tiles.dart';
export 'src/controller/document_controller.dart';
export 'src/controller/load_status.dart';
export 'src/controller/search_controller.dart';
export 'src/controller/selection.dart';
export 'src/controller/view_state.dart';
export 'src/controller/zoom.dart';
export 'src/errors.dart';
export 'src/format.dart';
export 'src/registry.dart';
export 'src/source.dart';
export 'src/view/office_document_view.dart';
export 'src/view/part_decoration.dart';
export 'src/view/strings.dart';
export 'src/view/view_options.dart';
export 'src/view/widgets/default_states.dart';
export 'src/view/widgets/office_thumbnail.dart'
    show OfficeThumbnail, OfficeThumbnailStrip;
export 'src/view/widgets/outline_view.dart';
export 'src/view/widgets/password_prompt.dart';
export 'src/view/widgets/search_bar.dart';
export 'src/viewer_limits.dart';
