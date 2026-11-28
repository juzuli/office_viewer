import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/support/image_debug.dart';

/// Debug-only `dart:ui` members that throw in release/profile builds. Tests
/// run with asserts on, so a direct use passes every test and then breaks
/// release apps (it once turned every web image into a crash).
const _debugOnly = ['debugDisposed', 'debugGetOpenHandleStackTraces'];

void main() {
  test('production code never reads debug-only image APIs directly', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('support/image_debug.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        for (final api in _debugOnly) {
          if (line.contains('.$api')) offenders.add('${f.path}:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'use imageDisposedInDebug / tryCloneImage instead',
    );
  });

  test('tryCloneImage returns null for a disposed image', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xFF000000), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(2, 2);
    picture.dispose();
    final copy = tryCloneImage(image);
    expect(copy, isNotNull);
    copy!.dispose();
    image.dispose();
    expect(tryCloneImage(image), isNull);
    expect(imageDisposedInDebug(image), isTrue); // asserts are on in tests
  });
}
