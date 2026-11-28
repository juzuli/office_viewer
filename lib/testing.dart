/// Test doubles for hosts that embed `office_viewer`.
///
/// ```dart
/// final registry = OfficeEngineRegistry(engines: [FakeOfficeEngine()]);
/// final controller = OfficeDocumentController(registry: registry);
/// ```
library;

export 'src/testing/fake_engine.dart';
