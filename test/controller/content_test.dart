import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/testing.dart';

Future<OfficeDocumentController> _ready(FakeOfficeEngine engine) async {
  final c = OfficeDocumentController(
    registry: OfficeEngineRegistry(engines: [engine]),
  );
  addTearDown(c.dispose);
  await c.load(const DocumentSource.file('a.pdf'));
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('loadPartText / loadLinks / loadOutline', () {
    test(
      'text is loaded and cached; documents without text give null',
      () async {
        final c = await _ready(
          FakeOfficeEngine(partCount: 2, partTexts: ['hello', 'world']),
        );
        final a = await c.loadPartText(1);
        expect(a!.text, 'world');
        expect(identical(await c.loadPartText(1), a), isTrue, reason: 'cached');
        expect(
          await c.loadPartText(9),
          isA<PartText>(),
          reason: 'out of range is empty text',
        );

        final none = await _ready(FakeOfficeEngine());
        expect(await none.loadPartText(0), isNull);
      },
    );

    test('links and outline come from the handle and are cached', () async {
      final links = {
        0: [
          const PartLink(
            partIndex: 0,
            rects: [Rect.fromLTWH(0, 0, 10, 10)],
            target: PartTarget(1),
          ),
        ],
      };
      final outline = [
        const OutlineNode(title: 'A', target: PartTarget(0)),
        const OutlineNode(
          title: 'B',
          children: [OutlineNode(title: 'B1')],
        ),
      ];
      final c = await _ready(FakeOfficeEngine(links: links, outline: outline));
      expect(await c.loadLinks(0), hasLength(1));
      expect(await c.loadLinks(1), isEmpty);
      final tree = await c.loadOutline();
      expect(tree.map((n) => n.title), ['A', 'B']);
      expect(identical(await c.loadOutline(), tree), isTrue);

      final plain = await _ready(FakeOfficeEngine());
      expect(await plain.loadLinks(0), isEmpty);
      expect(await plain.loadOutline(), isEmpty);
    });

    test('nothing open: everything is empty', () async {
      final c = OfficeDocumentController(registry: OfficeEngineRegistry());
      addTearDown(c.dispose);
      expect(await c.loadPartText(0), isNull);
      expect(await c.loadLinks(0), isEmpty);
      expect(await c.loadOutline(), isEmpty);
    });
  });

  group('selection', () {
    test('position and selection ordering', () {
      const a = DocumentTextPosition(1, 5);
      const b = DocumentTextPosition(2, 0);
      expect(a.compareTo(b), lessThan(0));
      expect(const DocumentTextPosition(1, 6).compareTo(a), greaterThan(0));
      expect(a, const DocumentTextPosition(1, 5));
      const forward = DocumentTextSelection(base: a, extent: b);
      const backward = DocumentTextSelection(base: b, extent: a);
      expect(forward.start, a);
      expect(forward.end, b);
      expect(backward.start, a);
      expect(backward.end, b);
      expect(forward.isCollapsed, isFalse);
      expect(const DocumentTextSelection.collapsed(a).isCollapsed, isTrue);
      expect(forward, const DocumentTextSelection(base: a, extent: b));
      expect(
        forward.hashCode,
        const DocumentTextSelection(base: a, extent: b).hashCode,
      );
    });

    test('setSelection publishes and clearSelection resets', () async {
      final c = await _ready(
        FakeOfficeEngine(partTexts: const ['abc', 'def', 'ghi']),
      );
      final seen = <DocumentTextSelection?>[];
      c.selectionListenable.addListener(() => seen.add(c.selection));
      const sel = DocumentTextSelection(
        base: DocumentTextPosition(0, 1),
        extent: DocumentTextPosition(0, 2),
      );
      c.setSelection(sel);
      c.clearSelection();
      expect(seen, [sel, null]);
    });

    test('selectAllInPart selects the whole text', () async {
      final c = await _ready(
        FakeOfficeEngine(partTexts: const ['abc', 'defg', 'ghi']),
      );
      await c.selectAllInPart(1);
      expect(c.selection!.start, const DocumentTextPosition(1, 0));
      expect(c.selection!.end, const DocumentTextPosition(1, 4));
      expect(await c.selectedText(), 'defg');
    });

    test('selectAllInPart does nothing for empty or missing text', () async {
      final c = await _ready(FakeOfficeEngine(partTexts: const ['', 'x']));
      await c.selectAllInPart(0);
      expect(c.selection, isNull);
      final none = await _ready(FakeOfficeEngine());
      await none.selectAllInPart(0);
      expect(none.selection, isNull);
    });

    test('selectedText spans parts and joins them with newlines', () async {
      final c = await _ready(
        FakeOfficeEngine(
          partTexts: const ['hello world', 'middle', 'last part'],
        ),
      );
      c.setSelection(
        const DocumentTextSelection(
          base: DocumentTextPosition(2, 4),
          extent: DocumentTextPosition(0, 6),
        ),
      );
      expect(await c.selectedText(), 'world\nmiddle\nlast');
      c.setSelection(
        const DocumentTextSelection.collapsed(DocumentTextPosition(0, 3)),
      );
      expect(await c.selectedText(), '');
      c.clearSelection();
      expect(await c.selectedText(), '');
    });

    test('offsets beyond the text are clamped', () async {
      final c = await _ready(FakeOfficeEngine(partTexts: const ['abc']));
      c.setSelection(
        const DocumentTextSelection(
          base: DocumentTextPosition(0, 1),
          extent: DocumentTextPosition(0, 99),
        ),
      );
      expect(await c.selectedText(), 'bc');
    });

    test('copySelection puts the text on the clipboard', () async {
      final c = await _ready(FakeOfficeEngine(partTexts: const ['copy me']));
      String? clipboard;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      expect(await c.copySelection(), isFalse, reason: 'nothing selected');
      await c.selectAllInPart(0);
      expect(await c.copySelection(), isTrue);
      expect(clipboard, 'copy me');
    });

    test('a new document clears the selection', () async {
      final c = await _ready(FakeOfficeEngine(partTexts: const ['abc']));
      await c.selectAllInPart(0);
      await c.load(const DocumentSource.file('b.pdf'));
      expect(c.selection, isNull);
    });
  });
}
