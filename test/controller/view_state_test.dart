import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

void main() {
  group('OfficeViewState', () {
    test('defaults and equality', () {
      const s = OfficeViewState();
      expect(s.part, 0);
      expect(s.zoom, ZoomLevel.fitWidth);
      expect(s.position, isNull);
      expect(s, const OfficeViewState());
      expect(s, isNot(const OfficeViewState(part: 1)));
      expect(s.hashCode, const OfficeViewState().hashCode);
    });

    test('survives a real JSON round trip', () {
      const original = OfficeViewState(
        part: 7,
        zoom: ZoomLevel.percent(133.5),
        position: Offset(12.5, 99),
      );
      final text = jsonEncode(original.toJson());
      final back = OfficeViewState.fromJson(
        jsonDecode(text) as Map<String, Object?>,
      );
      expect(back, original);
    });

    test('fromJson is tolerant of junk', () {
      expect(OfficeViewState.fromJson({}), const OfficeViewState());
      expect(
        OfficeViewState.fromJson({'part': -3, 'zoom': 'x', 'x': 'a', 'y': 1}),
        const OfficeViewState(),
      );
      expect(OfficeViewState.fromJson({'part': 4}).part, 4);
    });

    test('the controller exposes it and restore resumes it', () async {
      final registry = OfficeEngineRegistry(
        engines: [FakeOfficeEngine(partCount: 9)],
      );
      final a = OfficeDocumentController(registry: registry);
      addTearDown(a.dispose);
      await a.load(const DocumentSource.file('a.docx'));
      a.goToPart(6);
      a.setZoom(const ZoomLevel.percent(175));
      final saved = jsonEncode(a.viewState.toJson());

      final b = OfficeDocumentController(registry: registry);
      addTearDown(b.dispose);
      await b.load(
        const DocumentSource.file('a.docx'),
        restore: OfficeViewState.fromJson(
          jsonDecode(saved) as Map<String, Object?>,
        ),
      );
      expect(b.currentPart, 6);
      expect(b.zoom.percent, closeTo(175, 1));
    });
  });
}
