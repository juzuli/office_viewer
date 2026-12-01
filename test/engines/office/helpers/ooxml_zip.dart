import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Builds an OPC zip from `path -> String | Uint8List`.
Uint8List zipOf(Map<String, Object> parts) {
  final archive = Archive();
  for (final e in parts.entries) {
    final data = e.value is String
        ? utf8.encode(e.value as String)
        : (e.value as Uint8List);
    archive.addFile(ArchiveFile(e.key, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

const _xmlDecl = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _relNs = 'http://schemas.openxmlformats.org/package/2006/relationships';
const _relBase =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

String relsXml(List<(String id, String type, String target)> rels) =>
    '$_xmlDecl<Relationships xmlns="$_relNs">'
    '${rels.map((r) => '<Relationship Id="${r.$1}" Type="$_relBase/${r.$2}" Target="${r.$3}"${r.$2 == 'hyperlink' ? ' TargetMode="External"' : ''}/>').join()}'
    '</Relationships>';

const wNs = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const rNs =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

/// Minimal DOCX with [body] inside `w:body` (before the sectPr).
Uint8List docxOf({
  required String body,
  String sectPr =
      '<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>'
      '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" '
      'w:header="720" w:footer="720"/></w:sectPr>',
  Map<String, Object> extra = const {},
  List<(String, String, String)> rels = const [],
  String? stylesXml,
  String? numberingXml,
  String documentNsExtra = '',
}) {
  return zipOf({
    '[Content_Types].xml':
        '$_xmlDecl<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>',
    '_rels/.rels': relsXml([('rId1', 'officeDocument', 'word/document.xml')]),
    'word/_rels/document.xml.rels': relsXml(rels),
    'word/document.xml':
        '$_xmlDecl<w:document xmlns:w="$wNs" xmlns:r="$rNs" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" '
        'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" '
        'xmlns:wps="http://schemas.microsoft.com/office/word/2010/wordprocessingShape" '
        '$documentNsExtra>'
        '<w:body>$body$sectPr</w:body></w:document>',
    if (stylesXml != null) 'word/styles.xml': stylesXml,
    if (numberingXml != null) 'word/numbering.xml': numberingXml,
    ...extra,
  });
}

const pNs = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const aNs = 'http://schemas.openxmlformats.org/drawingml/2006/main';

/// One `a:xfrm`-bearing rectangle shape (EMU values).
String pptxRect({
  required int x,
  required int y,
  required int w,
  required int h,
  int id = 2,
  String fill = '4472C4',
  int rot = 0,
  String attrs = '',
  String text = '',
}) =>
    '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="S$id"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
    '<p:spPr><a:xfrm${rot != 0 ? ' rot="$rot"' : ''}$attrs><a:off x="$x" y="$y"/><a:ext cx="$w" cy="$h"/></a:xfrm>'
    '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
    '<a:solidFill><a:srgbClr val="$fill"/></a:solidFill></p:spPr>'
    '${text.isEmpty ? '' : '<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>$text</a:t></a:r></a:p></p:txBody>'}'
    '</p:sp>';

String pptxGroup(
  String children, {
  required int x,
  required int y,
  required int w,
  required int h,
  int? chX,
  int? chY,
  int? chW,
  int? chH,
}) =>
    '<p:grpSp><p:nvGrpSpPr><p:cNvPr id="9" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
    '<p:grpSpPr><a:xfrm><a:off x="$x" y="$y"/><a:ext cx="$w" cy="$h"/>'
    '<a:chOff x="${chX ?? x}" y="${chY ?? y}"/><a:chExt cx="${chW ?? w}" cy="${chH ?? h}"/></a:xfrm></p:grpSpPr>'
    '$children</p:grpSp>';

/// Minimal PPTX. [slides] are complete `p:sld` XML documents or, when they do
/// not start with `<`, just the spTree children.
Uint8List pptxOf(
  List<String> slides, {
  Map<String, Object> extra = const {},
  Map<int, List<(String, String, String)>> slideRels = const {},
}) {
  String slideXml(String s, [String attrs = '']) =>
      s.trimLeft().startsWith('<p:sld')
      ? s
      : '$_xmlDecl<p:sld xmlns:p="$pNs" xmlns:a="$aNs" xmlns:r="$rNs"$attrs>'
            '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            '<p:grpSpPr/>$s</p:spTree></p:cSld></p:sld>';
  return zipOf({
    '[Content_Types].xml':
        '$_xmlDecl<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
        '</Types>',
    '_rels/.rels': relsXml([
      ('rId1', 'officeDocument', 'ppt/presentation.xml'),
    ]),
    'ppt/presentation.xml':
        '$_xmlDecl<p:presentation xmlns:p="$pNs" xmlns:r="$rNs" xmlns:a="$aNs">'
        '<p:sldSz cx="9144000" cy="6858000"/><p:sldIdLst>'
        '${[for (var i = 0; i < slides.length; i++) '<p:sldId id="${256 + i}" r:id="rId${i + 1}"/>'].join()}'
        '</p:sldIdLst></p:presentation>',
    'ppt/_rels/presentation.xml.rels': relsXml([
      for (var i = 0; i < slides.length; i++)
        ('rId${i + 1}', 'slide', 'slides/slide${i + 1}.xml'),
    ]),
    for (var i = 0; i < slides.length; i++) ...{
      'ppt/slides/slide${i + 1}.xml': slideXml(slides[i]),
      if (slideRels[i] != null)
        'ppt/slides/_rels/slide${i + 1}.xml.rels': relsXml(slideRels[i]!),
    },
    ...extra,
  });
}

String pptxSld(String shapes, {String attrs = ''}) =>
    '<p:sld xmlns:p="$pNs" xmlns:a="$aNs" xmlns:r="$rNs"${attrs.isEmpty ? '' : ' $attrs'}>'
    '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
    '<p:grpSpPr/>$shapes</p:spTree></p:cSld></p:sld>';

const xNs = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';

/// Minimal XLSX with one sheet. [sheetXml] is the full `worksheet` element;
/// [styleXml] the `styleSheet` body (fonts/fills/borders/cellXfs).
Uint8List xlsxOf({
  required String sheetXml,
  String? stylesXml,
  List<String> sharedStrings = const [],
}) {
  final styles =
      stylesXml ??
      '<styleSheet xmlns="$xNs">'
          '<fonts count="1"><font><sz val="11"/><name val="Liberation Sans"/></font></fonts>'
          '<fills count="1"><fill><patternFill patternType="none"/></fill></fills>'
          '<borders count="1"><border/></borders>'
          '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellXfs>'
          '</styleSheet>';
  return zipOf({
    '[Content_Types].xml':
        '$_xmlDecl<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '</Types>',
    '_rels/.rels': relsXml([('rId1', 'officeDocument', 'xl/workbook.xml')]),
    'xl/workbook.xml':
        '$_xmlDecl<workbook xmlns="$xNs" xmlns:r="$rNs"><sheets>'
        '<sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
    'xl/_rels/workbook.xml.rels': relsXml([
      ('rId1', 'worksheet', 'worksheets/sheet1.xml'),
      ('rId2', 'sharedStrings', 'sharedStrings.xml'),
      ('rId3', 'styles', 'styles.xml'),
    ]),
    'xl/sharedStrings.xml':
        '$_xmlDecl<sst xmlns="$xNs" count="${sharedStrings.length}" uniqueCount="${sharedStrings.length}">'
        '${sharedStrings.map((s) => '<si><t>$s</t></si>').join()}</sst>',
    'xl/styles.xml': styles,
    'xl/worksheets/sheet1.xml': sheetXml,
  });
}

String xlsxSheet(String sheetData, {String pre = ''}) =>
    '<worksheet xmlns="$xNs">$pre<sheetData>$sheetData</sheetData></worksheet>';
