import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/engine_support.dart';

void main() {
  group('ByteBudgetLru', () {
    late List<String> evicted;
    late ByteBudgetLru<String, String> lru;

    setUp(() {
      evicted = [];
      lru = ByteBudgetLru<String, String>(
        maxBytes: 10,
        onEvict: (k, v) => evicted.add('$k=$v'),
      );
    });

    test('stores and counts bytes', () {
      expect(lru.put('a', 'A', 4), isTrue);
      expect(lru.put('b', 'B', 3), isTrue);
      expect(lru.usedBytes, 7);
      expect(lru.length, 2);
      expect(lru.get('a'), 'A');
      expect(lru.peek('b'), 'B');
      expect(lru.containsKey('c'), isFalse);
      expect(lru.get('c'), isNull);
      expect(evicted, isEmpty);
    });

    test('evicts least recently used first, calling onEvict', () {
      lru
        ..put('a', 'A', 4)
        ..put('b', 'B', 4);
      lru.get('a'); // a is now most recent
      lru.put('c', 'C', 4); // needs 4 more: evicts b
      expect(evicted, ['b=B']);
      expect(lru.keys, ['a', 'c']);
      expect(lru.usedBytes, 8);
    });

    test('peek does not refresh recency', () {
      lru
        ..put('a', 'A', 5)
        ..put('b', 'B', 5);
      lru.peek('a');
      lru.put('c', 'C', 5);
      expect(evicted, ['a=A']);
    });

    test('replacing a key disposes the old value and adjusts bytes', () {
      lru.put('a', 'old', 6);
      lru.put('a', 'new', 2);
      expect(evicted, ['a=old']);
      expect(lru.usedBytes, 2);
      expect(lru.get('a'), 'new');
    });

    test('an entry larger than the budget is rejected and not evicted', () {
      lru.put('a', 'A', 4);
      expect(lru.put('big', 'BIG', 11), isFalse);
      expect(lru.containsKey('big'), isFalse);
      expect(lru.length, 1);
      expect(
        evicted,
        isEmpty,
        reason: 'the caller still owns a rejected value',
      );
    });

    test('remove, trimTo and clear all call onEvict', () {
      lru
        ..put('a', 'A', 3)
        ..put('b', 'B', 3)
        ..put('c', 'C', 3);
      expect(lru.remove('b'), isTrue);
      expect(lru.remove('b'), isFalse);
      expect(evicted, ['b=B']);
      lru.trimTo(3);
      expect(evicted, ['b=B', 'a=A']);
      expect(lru.usedBytes, 3);
      lru.clear();
      expect(evicted, ['b=B', 'a=A', 'c=C']);
      expect(lru.isEmpty, isTrue);
      expect(lru.usedBytes, 0);
    });

    test('the budget can be lowered at runtime', () {
      lru
        ..put('a', 'A', 5)
        ..put('b', 'B', 5);
      lru.maxBytes = 4;
      lru.trimTo(lru.maxBytes);
      expect(lru.isEmpty, isTrue);
      expect(lru.put('c', 'C', 5), isFalse);
    });

    test('works without onEvict', () {
      final plain = ByteBudgetLru<int, int>(maxBytes: 2)
        ..put(1, 1, 2)
        ..put(2, 2, 2);
      expect(plain.keys, [2]);
    });
  });
}
