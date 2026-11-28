import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Dumps the parts of an XLSX package that the legacy XLS parity test
/// compares: sheet names, per-cell typed values with their number format, and
/// merged ranges.
///
/// The shape (stable, committed under `test/fixtures/legacy/expected/`):
///
/// ```json
/// {
///   "date1904": false,
///   "sheets": [
///     {
///       "name": "First Sheet",
///       "state": "visible",
///       "merges": ["A1:B2"],
///       "cells": {
///         "A1": {"kind": "str", "value": "text", "numFmtId": 0},
///         "B1": {"kind": "num", "value": "3.5", "numFmtId": 2, "fmt": "0.00"}
///       }
///     }
///   ]
/// }
/// ```
///
/// `kind` is `str`, `num`, `bool` or `err`; `value` is the display-independent
/// value (shared strings resolved, numbers as written). `fmt` is present only
/// for custom (>= 164) number formats; built-in ids are resolved by the
/// consumer. Cells with no value are omitted.
Map<String, Object?> dumpXlsx(Uint8List xlsx) {
  final archive = ZipDecoder().decodeBytes(xlsx);
  String? text(String path) {
    final f = archive.findFile(path);
    if (f == null) return null;
    return String.fromCharCodes(f.content as List<int>);
  }

  final workbook = XmlDocument.parse(text('xl/workbook.xml')!);
  final rels = XmlDocument.parse(text('xl/_rels/workbook.xml.rels')!);
  final relTarget = <String, String>{
    for (final r in rels.findAllElements('Relationship'))
      r.getAttribute('Id')!: r.getAttribute('Target')!,
  };

  final shared = <String>[];
  final sstXml = text('xl/sharedStrings.xml');
  if (sstXml != null) {
    for (final si in XmlDocument.parse(sstXml).findAllElements('si')) {
      shared.add(si.findAllElements('t').map((t) => t.innerText).join());
    }
  }

  final numFmts = <int, String>{};
  final xfFmt = <int>[];
  final stylesXml = text('xl/styles.xml');
  if (stylesXml != null) {
    final styles = XmlDocument.parse(stylesXml);
    for (final n in styles.findAllElements('numFmt')) {
      numFmts[int.parse(n.getAttribute('numFmtId')!)] = n.getAttribute(
        'formatCode',
      )!;
    }
    final cellXfs = styles.findAllElements('cellXfs').firstOrNull;
    if (cellXfs != null) {
      for (final xf in cellXfs.findElements('xf')) {
        xfFmt.add(int.tryParse(xf.getAttribute('numFmtId') ?? '') ?? 0);
      }
    }
  }

  final date1904 =
      workbook
          .findAllElements('workbookPr')
          .firstOrNull
          ?.getAttribute('date1904') ==
      '1';

  final sheets = <Map<String, Object?>>[];
  for (final s in workbook.findAllElements('sheet')) {
    final name = s.getAttribute('name')!;
    final state = s.getAttribute('state') ?? 'visible';
    String? rid;
    for (final a in s.attributes) {
      if (a.name.local == 'id') rid = a.value;
    }
    var target = relTarget[rid] ?? '';
    target = target.startsWith('/') ? target.substring(1) : 'xl/$target';
    final sheetXml = text(target);
    final cells = <String, Object?>{};
    final merges = <String>[];
    if (sheetXml != null) {
      final doc = XmlDocument.parse(sheetXml);
      for (final c in doc.findAllElements('c')) {
        final ref = c.getAttribute('r');
        if (ref == null) continue;
        final t = c.getAttribute('t');
        final v = c.getElement('v')?.innerText;
        final isEl = c.getElement('is');
        String? value;
        String kind;
        switch (t) {
          case 's':
            final i = int.tryParse(v ?? '');
            value = i != null && i < shared.length ? shared[i] : null;
            kind = 'str';
          case 'inlineStr':
            value = isEl?.findAllElements('t').map((e) => e.innerText).join();
            kind = 'str';
          case 'str':
            value = v;
            kind = 'str';
          case 'b':
            value = v;
            kind = 'bool';
          case 'e':
            value = v;
            kind = 'err';
          default:
            value = v;
            kind = 'num';
        }
        if (value == null || value.isEmpty) continue;
        final xf = int.tryParse(c.getAttribute('s') ?? '') ?? 0;
        final fmtId = xf < xfFmt.length ? xfFmt[xf] : 0;
        cells[ref] = {
          'kind': kind,
          'value': value,
          'numFmtId': fmtId,
          if (numFmts.containsKey(fmtId)) 'fmt': numFmts[fmtId],
        };
      }
      for (final m in doc.findAllElements('mergeCell')) {
        final ref = m.getAttribute('ref');
        if (ref != null) merges.add(ref);
      }
    }
    sheets.add({
      'name': name,
      'state': state,
      'merges': merges,
      'cells': cells,
    });
  }
  return {'date1904': date1904, 'sheets': sheets};
}
