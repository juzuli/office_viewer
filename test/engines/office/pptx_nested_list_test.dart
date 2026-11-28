import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/package_reader.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_inheritance.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_layout.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_parser.dart';
import 'package:office_viewer/src/engines/office/ooxml/theme/theme.dart';
import 'helpers/display_list_util.dart';

void main() {
  test('Project Goals nested levels indent and use en-dash bullets', () async {
    final bytes = await File('example_app/assets/sample_deck.pptx')
        .readAsBytes();
    final doc = await const PptxParser().parse(PackageReader.open(bytes));
    final slide = const PptxInheritance().merge(doc.slides[2]);
    final body = slide.shapes.whereType<PptxShape>().firstWhere(
      (s) => s.placeholderType == 'body',
    );
    final paras = body.textBody!.paragraphs
        .where((p) => p.runs.any((r) => r.text.trim().isNotEmpty))
        .toList();

    expect(paras.map((p) => p.level).toList(), [0, 1, 1, 0, 1, 1]);
    expect(paras[0].bullet, '•');
    expect(paras[1].bullet, '–');
    expect(
      paras[1].style.indentLeftPt,
      greaterThan(paras[0].style.indentLeftPt),
    );
    expect(
      paras[1].runs.first.style.fontSizePt,
      lessThan(paras[0].runs.first.style.fontSizePt),
    );

    final theme = OfficeTheme(
      colorScheme: ThemeColorScheme.parse(doc.theme.themeXml!),
      fontScheme: ThemeFontScheme.parse(doc.theme.themeXml!),
    );
    final dl = const PptxLayout()
        .layout(slide, theme, applyInheritance: false)
        .display;
    final markers = placedTexts(dl)
        .expand((t) => t.op.block.paras)
        .map((p) => p.marker?.text)
        .toList();
    expect(markers, contains('–'));
    expect(markers, contains('•'));
  });
}
