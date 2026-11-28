// Golden renders of a CSV and a TXT file through the Office engine.
//
// Tagged `golden`: macOS only (other hosts antialias text differently).
// Regenerate with:
//
//   flutter test --tags golden --update-goldens \
//     test/engines/office/text/text_goldens_test.dart
@Tags(['golden'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/office/office_internals.dart';

final bool _skip = !Platform.isMacOS;

const _csv = '''Region;Product;Units;Revenue;Note
North;Bolt M8;1200;4,50;"quoted; with semicolon"
South;"Nut ""hex"""; 980;3,10;ok
East;Washer;15000;0,25;=SUM(C2:C3) stays text
West;Spring;42;12,00;
''';

final String _txt = [
  'README',
  '======',
  '',
  'A plain text file is shown in a monospace font on a Letter page.',
  'Tabs expand:\tcolumn two\tcolumn three',
  '',
  '  indented line with trailing text that is long enough to wrap around the '
      'right margin of the page and continue on the next line.',
  '',
  'Unicode: café, naïve, 日本語, € 100',
].join('\n');

Future<void> _golden(
  WidgetTester tester,
  Uint8List bytes,
  String name,
  String golden,
) async {
  final handle = (await tester.runAsync(
    () => OfficeSuiteEngine().open(DocumentSource.bytes(bytes, fileName: name)),
  ))!;
  addTearDown(() => handle.close());
  final part = handle.parts.first;
  final tile =
      (await tester.runAsync(
            () => handle.renderTile(
              TileRequest(
                partIndex: 0,
                region: Offset.zero & part.size,
                scale: 1.5,
              ),
            ),
          ))!
          as ImageTile;
  await expectLater(tile.image, matchesGoldenFile('goldens/$golden'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('CSV renders as a sheet', (tester) async {
    await _golden(
      tester,
      Uint8List.fromList(latin1.encode(_csv)),
      'sales.csv',
      'sample_csv.png',
    );
  }, skip: _skip);

  testWidgets('TXT renders as monospace pages', (tester) async {
    await _golden(
      tester,
      Uint8List.fromList(utf8.encode(_txt)),
      'readme.txt',
      'sample_txt.png',
    );
  }, skip: _skip);
}
