import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/painting.dart' show Axis;
import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/view/viewport/document_layout.dart';

void main() {
  group('StripLayout', () {
    test('places parts by prefix sums and centres them across', () {
      final l = StripLayout(
        axis: Axis.vertical,
        gap: 10,
        padding: 20,
        sizes: const [Size(100, 200), Size(60, 100), Size(100, 50)],
      );
      expect(l.partCount, 3);
      expect(l.crossExtent, 140);
      expect(l.partRect(0), const Rect.fromLTWH(20, 20, 100, 200));
      expect(l.partRect(1), const Rect.fromLTWH(40, 230, 60, 100));
      expect(l.partRect(2), const Rect.fromLTWH(20, 340, 100, 50));
      expect(l.contentSize, const Size(140, 410));
    });

    test('a horizontal strip swaps the axes', () {
      final l = StripLayout(
        axis: Axis.horizontal,
        gap: 10,
        padding: 5,
        sizes: const [Size(100, 200), Size(60, 100)],
      );
      expect(l.partRect(0), const Rect.fromLTWH(5, 5, 100, 200));
      expect(l.partRect(1), const Rect.fromLTWH(115, 55, 60, 100));
      expect(l.contentSize, const Size(180, 210));
    });

    test('invalid sizes are clamped to 1 pt', () {
      final l = StripLayout(
        axis: Axis.vertical,
        sizes: const [Size(0, double.nan), Size(-5, double.infinity)],
      );
      expect(l.sizeOf(0), const Size(1, 1));
      expect(l.sizeOf(1), const Size(1, 1));
    });

    test('append never shifts existing parts along the main axis; cross '
        'growth is reported as a compensating delta (property)', () {
      final rnd = math.Random(3);
      for (final axis in Axis.values) {
        final l = StripLayout(axis: axis, gap: 8, padding: 12);
        final vertical = axis == Axis.vertical;
        for (var i = 0; i < 300; i++) {
          final before = [for (var k = 0; k < l.partCount; k++) l.partRect(k)];
          final size = Size(
            50 + rnd.nextDouble() * 800,
            50 + rnd.nextDouble() * 800,
          );
          final delta = l.append(size);
          for (var k = 0; k < before.length; k++) {
            final after = l.partRect(k);
            final expected = before[k].shift(delta.originShift);
            expect(after.left, closeTo(expected.left, 1e-9));
            expect(after.top, closeTo(expected.top, 1e-9));
            expect(after.width, closeTo(before[k].width, 1e-9));
            expect(after.height, closeTo(before[k].height, 1e-9));
            // Main axis: no movement at all.
            if (vertical) {
              expect(after.top, before[k].top);
              expect(delta.originShift.dy, 0);
            } else {
              expect(after.left, before[k].left);
              expect(delta.originShift.dx, 0);
            }
          }
        }
      }
    });

    test('the first part and an equally wide one give a zero delta', () {
      final l = StripLayout(axis: Axis.vertical, padding: 4);
      expect(l.append(const Size(100, 100)).isZero, isTrue);
      expect(l.append(const Size(100, 100)).isZero, isTrue);
      final wider = l.append(const Size(140, 100));
      expect(wider.originShift, const Offset(20, 0));
    });

    test('visibleRange at both ends of a huge strip', () {
      final l = StripLayout(
        axis: Axis.vertical,
        gap: 12,
        padding: 12,
        sizes: List.filled(10000, const Size(612, 792)),
      );
      expect(l.partCount, 10000);
      expect(l.visibleRange(const Rect.fromLTWH(0, 0, 612, 600)), (0, 0));
      final bottom = l.contentSize.height;
      expect(l.visibleRange(Rect.fromLTWH(0, bottom - 600, 612, 600)), (
        9999,
        9999,
      ));
      // A window straddling parts 1 and 2.
      final r = l.visibleRange(
        Rect.fromLTWH(0, l.mainStart(2) - 100, 612, 200),
      );
      expect(r, (1, 2));
      // Outside the content.
      expect(l.visibleRange(Rect.fromLTWH(0, bottom + 10, 10, 10)), isNull);
      expect(l.visibleRange(const Rect.fromLTWH(0, -50, 10, 10)), isNull);
    });

    test('a pending slot reserves the space after the last part', () {
      final l = StripLayout(
        axis: Axis.vertical,
        gap: 10,
        padding: 10,
        sizes: const [Size(100, 200)],
      );
      expect(l.pendingRect, isNull);
      final before = l.contentSize;
      l.pending = true;
      expect(l.pendingRect, const Rect.fromLTWH(10, 220, 100, 200));
      expect(l.contentSize.height, before.height + 210);
      // Existing parts do not move when it appears or turns into a part.
      expect(l.partRect(0), const Rect.fromLTWH(10, 10, 100, 200));
      l.append(const Size(100, 200));
      expect(l.partRect(1), const Rect.fromLTWH(10, 220, 100, 200));
    });

    test('partAtMain picks the last part starting at or before a position', () {
      final l = StripLayout(
        axis: Axis.vertical,
        gap: 10,
        sizes: const [Size(10, 100), Size(10, 100), Size(10, 100)],
      );
      expect(l.partAtMain(-5), 0);
      expect(l.partAtMain(105), 0, reason: 'in the gap after part 0');
      expect(l.partAtMain(110), 1);
      expect(l.partAtMain(10000), 2);
      expect(StripLayout(axis: Axis.vertical).partAtMain(0), isNull);
    });
  });

  group('SinglePartLayout', () {
    test('every part shares the same corner; only the current is visible', () {
      final l = SinglePartLayout(
        padding: 10,
        sizes: const [Size(100, 200), Size(300, 50)],
      );
      expect(l.partRect(0), const Rect.fromLTWH(10, 10, 100, 200));
      expect(l.partRect(1), const Rect.fromLTWH(10, 10, 300, 50));
      expect(l.contentSize, const Size(120, 220));
      expect(l.visibleRange(const Rect.fromLTWH(0, 0, 50, 50)), (0, 0));
      l.current = 1;
      expect(l.contentSize, const Size(320, 70));
      expect(l.visibleRange(const Rect.fromLTWH(0, 0, 50, 50)), (1, 1));
      expect(l.visibleRange(const Rect.fromLTWH(1000, 0, 50, 50)), isNull);
      expect(l.append(const Size(1, 1)).isZero, isTrue);
      expect(l.partCount, 3);
    });
  });
}
