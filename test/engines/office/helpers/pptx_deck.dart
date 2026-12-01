import 'dart:typed_data';

import 'package:office_viewer/src/engines/office/model/display_list.dart';
import 'package:office_viewer/src/engines/office/ooxml/opc/package_reader.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_ir.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_layout.dart';
import 'package:office_viewer/src/engines/office/ooxml/pptx/pptx_parser.dart';
import 'package:office_viewer/src/engines/office/ooxml/theme/theme.dart';

import 'ooxml_zip.dart';

const _decl = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

/// An Office-like theme: colours, fonts and a format scheme.
const defaultThemeXml =
    '$_decl<a:theme xmlns:a="$aNs" name="T"><a:themeElements>'
    '<a:clrScheme name="C">'
    '<a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'
    '<a:dk2><a:srgbClr val="44546A"/></a:dk2><a:lt2><a:srgbClr val="E7E6E6"/></a:lt2>'
    '<a:accent1><a:srgbClr val="4472C4"/></a:accent1><a:accent2><a:srgbClr val="ED7D31"/></a:accent2>'
    '<a:accent3><a:srgbClr val="A5A5A5"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4>'
    '<a:accent5><a:srgbClr val="5B9BD5"/></a:accent5><a:accent6><a:srgbClr val="70AD47"/></a:accent6>'
    '<a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink>'
    '</a:clrScheme>'
    '<a:fontScheme name="F"><a:majorFont><a:latin typeface="Calibri Light"/></a:majorFont>'
    '<a:minorFont><a:latin typeface="Calibri"/></a:minorFont></a:fontScheme>'
    '<a:fmtScheme name="Office">'
    '<a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    '<a:gradFill><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:lumMod val="110000"/></a:schemeClr></a:gs>'
    '<a:gs pos="100000"><a:schemeClr val="phClr"><a:lumMod val="90000"/></a:schemeClr></a:gs></a:gsLst>'
    '<a:lin ang="5400000" scaled="0"/></a:gradFill>'
    '<a:gradFill><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"/></a:gs>'
    '<a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="80000"/></a:schemeClr></a:gs></a:gsLst>'
    '<a:lin ang="5400000" scaled="0"/></a:gradFill></a:fillStyleLst>'
    '<a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>'
    '<a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln>'
    '<a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>'
    '<a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>'
    '<a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    '<a:gradFill><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"/></a:gs>'
    '<a:gs pos="100000"><a:schemeClr val="phClr"><a:lumMod val="50000"/></a:schemeClr></a:gs></a:gsLst>'
    '<a:lin ang="5400000" scaled="0"/></a:gradFill></a:bgFillStyleLst>'
    '</a:fmtScheme></a:themeElements></a:theme>';

String _part(String root, String shapes, String bg, {String extra = ''}) =>
    '$_decl<p:$root xmlns:p="$pNs" xmlns:a="$aNs" xmlns:r="$rNs">'
    '<p:cSld>$bg<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
    '<p:grpSpPr/>$shapes</p:spTree></p:cSld>$extra</p:$root>';

/// A PPTX with a theme, one master, one layout and one slide per entry of
/// [slideShapes] (each is the content of an `spTree`). [slideBg], [layoutBg]
/// and [masterBg] are `<p:bg>…</p:bg>` elements. [layoutExtra] /
/// [slideExtra] go after `cSld` (e.g. ` showMasterSp="0"` is an attribute:
/// use [layoutAttrs] / [slideAttrs]).
Uint8List deckOf({
  required List<String> slideShapes,
  String layoutShapes = '',
  String masterShapes = '',
  String slideBg = '',
  String layoutBg = '',
  String masterBg = '',
  String masterTxStyles = '<p:txStyles/>',
  String layoutAttrs = '',
  String slideAttrs = '',
  String themeXml = defaultThemeXml,
  Map<String, Object> media = const {},
  List<(String, String, String)> slideRels = const [],
  int cx = 9144000,
  int cy = 6858000,
}) {
  String attrs(String part, String a) =>
      a.isEmpty ? part : part.replaceFirst('xmlns:r=', '$a xmlns:r=');
  final slides = <String>[
    for (final s in slideShapes) attrs(_part('sld', s, slideBg), slideAttrs),
  ];
  return zipOf({
    '[Content_Types].xml':
        '$_decl<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="png" ContentType="image/png"/>'
        '</Types>',
    '_rels/.rels': relsXml([
      ('rId1', 'officeDocument', 'ppt/presentation.xml'),
    ]),
    'ppt/presentation.xml':
        '$_decl<p:presentation xmlns:p="$pNs" xmlns:r="$rNs" xmlns:a="$aNs">'
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rIdM"/></p:sldMasterIdLst>'
        '<p:sldSz cx="$cx" cy="$cy"/><p:sldIdLst>'
        '${[for (var i = 0; i < slides.length; i++) '<p:sldId id="${256 + i}" r:id="rId${i + 1}"/>'].join()}'
        '</p:sldIdLst></p:presentation>',
    'ppt/_rels/presentation.xml.rels': relsXml([
      for (var i = 0; i < slides.length; i++)
        ('rId${i + 1}', 'slide', 'slides/slide${i + 1}.xml'),
      ('rIdM', 'slideMaster', 'slideMasters/slideMaster1.xml'),
      ('rIdT', 'theme', 'theme/theme1.xml'),
    ]),
    'ppt/theme/theme1.xml': themeXml,
    for (var i = 0; i < slides.length; i++) ...{
      'ppt/slides/slide${i + 1}.xml': slides[i],
      'ppt/slides/_rels/slide${i + 1}.xml.rels': relsXml([
        ('rIdL', 'slideLayout', '../slideLayouts/slideLayout1.xml'),
        ...slideRels,
      ]),
    },
    'ppt/slideLayouts/slideLayout1.xml': attrs(
      _part('sldLayout', layoutShapes, layoutBg),
      layoutAttrs,
    ),
    'ppt/slideLayouts/_rels/slideLayout1.xml.rels': relsXml([
      ('rId1', 'slideMaster', '../slideMasters/slideMaster1.xml'),
    ]),
    'ppt/slideMasters/slideMaster1.xml': _part(
      'sldMaster',
      masterShapes,
      masterBg,
      extra: masterTxStyles,
    ),
    'ppt/slideMasters/_rels/slideMaster1.xml.rels': relsXml([
      ('rId1', 'slideLayout', '../slideLayouts/slideLayout1.xml'),
      ('rId2', 'theme', '../theme/theme1.xml'),
    ]),
    ...media,
  });
}

/// Parses [bytes] and lays out slide [index].
Future<({PptxDocument doc, DisplayList list, OfficeTheme theme})> renderSlide(
  Uint8List bytes, {
  int index = 0,
}) async {
  final doc = await const PptxParser().parse(PackageReader.open(bytes));
  final xml = doc.theme.themeXml ?? '';
  final theme = OfficeTheme(
    colorScheme: xml.isEmpty
        ? ThemeColorScheme.defaults
        : ThemeColorScheme.parse(xml),
    fontScheme: xml.isEmpty
        ? ThemeFontScheme.defaults
        : ThemeFontScheme.parse(xml),
  );
  final list = const PptxLayout().layout(doc.slides[index], theme).display;
  return (doc: doc, list: list, theme: theme);
}

/// `<p:sp>` with free-form [spPr] contents and optional [txBody] / [style].
String sp({
  int id = 2,
  String nvPr = '',
  required String spPr,
  String txBody = '',
  String style = '',
}) =>
    '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="S$id"/><p:cNvSpPr/><p:nvPr>$nvPr</p:nvPr></p:nvSpPr>'
    '<p:spPr>$spPr</p:spPr>$style$txBody</p:sp>';

String xfrm(int x, int y, int w, int h, {String attrs = ''}) =>
    '<a:xfrm$attrs><a:off x="$x" y="$y"/><a:ext cx="$w" cy="$h"/></a:xfrm>';

String prst(String name, {String av = ''}) =>
    '<a:prstGeom prst="$name"><a:avLst>$av</a:avLst></a:prstGeom>';

String solid(String hex) =>
    '<a:solidFill><a:srgbClr val="$hex"/></a:solidFill>';

String txt(String paras, {String bodyPr = '<a:bodyPr/>', String lst = ''}) =>
    '<p:txBody>$bodyPr<a:lstStyle>$lst</a:lstStyle>$paras</p:txBody>';

/// One paragraph with one run.
String para(
  String text, {
  String pAttrs = '',
  String pInner = '',
  String rAttrs = '',
  String rInner = '',
}) =>
    '<a:p><a:pPr$pAttrs>$pInner</a:pPr>'
    '<a:r><a:rPr$rAttrs>$rInner</a:rPr><a:t>$text</a:t></a:r></a:p>';
