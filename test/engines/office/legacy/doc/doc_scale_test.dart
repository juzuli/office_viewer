// A large document reads in linear time and bounded memory.
import 'package:flutter_test/flutter_test.dart';

import 'doc_test_util.dart';
import 'doc_writer.dart';

void main() {
  test('20,000 formatted paragraphs and a 2,000 row table read quickly', () {
    final w = DocWriter();
    for (var i = 0; i < 20000; i++) {
      w.main
        ..run('Paragraph $i: ')
        ..run('bold words', chpx: bold())
        ..run(' and a plain tail with café.')
        ..endPara(papx: i.isEven ? justify(3) : spaceAfter(120));
    }
    w.main.table(
      [
        for (var r = 0; r < 2000; r++) ['r$r', 'b', 'c'],
      ],
      boundaries: [0, 2000, 4000, 6000],
    );
    final bytes = w.build();
    final sw = Stopwatch()..start();
    final doc = readBytes(bytes).document;
    sw.stop();
    expect(paragraphs(doc.body), hasLength(20000));
    expect(tables(doc.body).single.rows, hasLength(2000));
    expect(
      sw.elapsedMilliseconds,
      lessThan(8000),
      reason: 'reading took ${sw.elapsedMilliseconds} ms',
    );
  });
}
