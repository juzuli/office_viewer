// P9a: tab stops and leaders, run formatting (spacing, highlight, small caps,
// baseline shift) and RTL paragraphs in the text layout.
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/fonts/font_registry.dart';
import 'package:office_viewer/src/engines/office/model/style.dart';
import 'package:office_viewer/src/engines/office/model/text_block.dart';
import 'package:office_viewer/src/engines/office/paint/text_layout.dart';

const _run = ComputedRunStyle(fontSizePt: 12);

TextPara _para(
  String text, {
  List<TabStop> tabs = const [],
  ComputedParaStyle? base,
  ComputedRunStyle run = _run,
}) => TextPara.plain(
  text,
  run,
  style: ComputedParaStyle(
    lineSpacingMultiple: 1.0,
    tabs: tabs,
    alignment: base?.alignment ?? ui.TextAlign.left,
    rtl: base?.rtl ?? false,
  ),
);

LaidOutBlock _layout(TextPara p, {double width = 400}) =>
    layoutTextBlock(TextBlock(paras: [p]), width, FontRegistry.instance);

ui.Rect _box(LaidOutBlock b, int from, int to) {
  final boxes = b.paras.first.paragraph.getBoxesForRange(from, to);
  return ui.Rect.fromLTRB(
    boxes.map((e) => e.left).reduce((a, c) => a < c ? a : c),
    boxes.first.top,
    boxes.map((e) => e.right).reduce((a, c) => a > c ? a : c),
    boxes.first.bottom,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => FontRegistry.instance.ensureRegistered());

  group('tab stops', () {
    test('a left stop moves the next text to the stop', () {
      final b = _layout(_para('A\tB', tabs: const [TabStop(200)]));
      expect(_box(b, 2, 3).left, closeTo(200, 1));
      b.dispose();
    });

    test('a right stop ends the following text at the stop', () {
      final b = _layout(
        _para('A\tLabel', tabs: const [TabStop(300, TabAlign.right)]),
      );
      expect(_box(b, 2, 7).right, closeTo(300, 1));
      b.dispose();
    });

    test('a center stop centres the following text on the stop', () {
      final b = _layout(
        _para('A\tMid', tabs: const [TabStop(250, TabAlign.center)]),
      );
      final r = _box(b, 2, 5);
      expect((r.left + r.right) / 2, closeTo(250, 1));
      b.dispose();
    });

    test('a decimal stop aligns the decimal point', () {
      final b = _layout(
        _para('x\t12.50', tabs: const [TabStop(200, TabAlign.decimal)]),
      );
      // "12" ends at the stop, so the point starts there.
      expect(_box(b, 2, 4).right, closeTo(200, 1));
      b.dispose();
    });

    test('without custom stops tabs advance to the default grid', () {
      final b = _layout(_para('A\tB\tC'));
      expect(_box(b, 2, 3).left, closeTo(36, 1));
      expect(_box(b, 4, 5).left, closeTo(72, 1));
      b.dispose();
    });

    test('a leader adds an overlay that stays inside the tab gap', () {
      final b = _layout(
        _para(
          'Chapter\t12',
          tabs: const [TabStop(300, TabAlign.right, TabLeader.dot)],
        ),
      );
      final o = b.paras.first.overlays;
      expect(o, hasLength(1));
      final gap = _box(b, 7, 8);
      expect(o.single.clip!.right, closeTo(gap.right, 3));
      expect(_box(b, 8, 10).right, closeTo(300, 1));
      b.dispose();
    });

    test('tab positions count the paragraph indent', () {
      final b = _layout(
        TextPara.plain(
          'A\tB',
          _run,
          style: const ComputedParaStyle(
            lineSpacingMultiple: 1.0,
            indentLeftPt: 50,
            tabs: [TabStop(200)],
          ),
        ),
      );
      // The box starts at x = 50, the stop is 200 from the text area.
      expect(b.paras.first.dx + _box(b, 2, 3).left, closeTo(200, 1));
      b.dispose();
    });

    test('text offsets are unchanged by tabs (selection and search)', () {
      final p = _para('A\tB\tC', tabs: const [TabStop(100), TabStop(200)]);
      final b = _layout(p);
      expect(b.paras.first.paragraph.getBoxesForRange(4, 5), isNotEmpty);
      expect(_box(b, 4, 5).left, closeTo(200, 1));
      b.dispose();
    });
  });

  group('run formatting', () {
    test('superscript and subscript runs become baseline-shifted overlays', () {
      const sup = ComputedRunStyle(
        fontSizePt: 12,
        vertAlign: VertAlign.superscript,
      );
      final p = TextPara(
        text: 'x2',
        runs: const [
          StyledRun(start: 0, end: 1, style: _run),
          StyledRun(start: 1, end: 2, style: sup),
        ],
        style: const ComputedParaStyle(lineSpacingMultiple: 1.0),
      );
      final b = _layout(p);
      final o = b.paras.first.overlays;
      expect(o, hasLength(1));
      // Raised above the baseline of the first character.
      final base = b.paras.first.paragraph.alphabeticBaseline;
      expect(
        o.single.offset.dy + o.single.paragraph.alphabeticBaseline,
        lessThan(base - 2),
      );
      b.dispose();
    });

    test('letter spacing widens a run', () {
      const spaced = ComputedRunStyle(fontSizePt: 12, letterSpacingPt: 3);
      final plain = _layout(_para('abcdef'));
      final wide = _layout(_para('abcdef', run: spaced));
      expect(
        wide.paras.first.paragraph.maxIntrinsicWidth -
            plain.paras.first.paragraph.maxIntrinsicWidth,
        closeTo(18, 1),
      );
      plain.dispose();
      wide.dispose();
    });

    test('small caps keeps the text but uses capitals at a smaller size', () {
      const caps = ComputedRunStyle(fontSizePt: 12, smallCaps: true);
      final small = _layout(_para('abc', run: caps));
      final upper = _layout(_para('ABC'));
      final lower = _layout(_para('abc'));
      final w = small.paras.first.paragraph.maxIntrinsicWidth;
      expect(w, lessThan(upper.paras.first.paragraph.maxIntrinsicWidth));
      expect(
        w,
        isNot(closeTo(lower.paras.first.paragraph.maxIntrinsicWidth, 0.01)),
      );
      small.dispose();
      upper.dispose();
      lower.dispose();
    });

    test('an RTL paragraph lays Hebrew out right to left', () {
      final p = _para(
        'שלום עולם',
        base: const ComputedParaStyle(rtl: true, alignment: ui.TextAlign.right),
      );
      final b = _layout(p);
      final first = _box(b, 0, 1);
      final last = _box(b, 8, 9);
      expect(first.left, greaterThan(last.left));
      expect(_box(b, 0, 9).right, closeTo(400, 2));
      b.dispose();
    });
  });
}
