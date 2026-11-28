import 'dart:typed_data';

import '../../../../errors.dart';
import '../../container/cfb_reader.dart';
import '../../crypto/legacy_streams.dart';
import '../../limits.dart';
import '../../ooxml/xlsx/cell_ref.dart';
import '../../ooxml/xlsx/xlsx_models.dart';
import '../legacy_common.dart';
import '../odraw/odraw_blip.dart';
import '../odraw/odraw_records.dart';
import '../odraw/odraw_shapes.dart';
import 'biff_reader.dart';
import 'records.dart';
import 'sst.dart';
import 'xf_styles.dart';

/// Reads a legacy Excel 97-2003 workbook (BIFF8, [MS-XLS]) into the
/// [XlsxWorkbook] IR that the XLSX pipeline already lays out and paints.
///
/// ```dart
/// final workbook = XlsReader().readFile(bytes); // a whole .xls file
/// ```
///
/// Supported: workbook globals (`BOF`/`EOF`, `BOUNDSHEET8` with hidden
/// state, `SST` incl. `CONTINUE` splits, `FONT`, `FORMAT`, `XF`, `PALETTE`,
/// `DATEMODE`, `CODEPAGE`), and per sheet `DIMENSIONS`, `ROW`, `COLINFO`,
/// `DEFCOLWIDTH`, `DEFAULTROWHEIGHT`, `LABELSST`, `LABEL`, `NUMBER`, `RK`,
/// `MULRK`, `BOOLERR`, `BLANK`, `MULBLANK`, `FORMULA` (cached result, incl.
/// string results from the following `STRING`), `MERGECELLS`, `HLINK`,
/// `WINDOW2`, `PANE` and the pictures of `MSODRAWING` / `MSODRAWINGGROUP`
/// (through the OfficeArt reader). Charts and other drawing objects are skipped
/// and reported in [XlsxWorkbook.warnings]; formula text is not decoded
/// (cached values are shown).
///
/// Errors are typed: BIFF5/7 is [UnsupportedFormatError], an encrypted
/// workbook is decrypted with [password] (RC4 and RC4 CryptoAPI, see
/// `decryptXlsStream`; the default Excel password `VelvetSweatshop` is tried
/// when none is given) and fails with [PasswordRequiredError] /
/// [IncorrectPasswordError] (XOR obfuscation is unsupported), a damaged file is [CorruptDocumentError] and breaches of
/// [ResourceLimits] ([ResourceLimits.maxTableCells], `maxSheetCells`,
/// `maxMergedRanges`, `maxCfbEntries`) are [ResourceLimitError].
class XlsReader {
  XlsReader({
    this.limits = ResourceLimits.defaults,
    this.includeHidden = false,
    this.password,
  });

  final ResourceLimits limits;

  /// The password for an encrypted workbook. Not stored beyond the read.
  final String? password;

  /// Keep hidden and very hidden sheets (flagged [XlsxSheet.hidden]). By
  /// default they are left out, like the OOXML parser does.
  final bool includeHidden;

  /// Reads a whole `.xls` file (a compound file holding a `Workbook` or
  /// `Book` stream).
  XlsxWorkbook readFile(Uint8List fileBytes) {
    final cfb = CfbReader.parse(fileBytes, limits: limits);
    return readCfb(cfb);
  }

  /// Reads the workbook stream of an already parsed container.
  XlsxWorkbook readCfb(CfbReader cfb) {
    final entry = cfb.find('Workbook') ?? cfb.find('Book');
    if (entry == null || !entry.isStream) {
      throw const CorruptDocumentError('The file has no Excel workbook.');
    }
    final stream = cfb.read(entry, maxBytes: limits.maxUncompressedBytes);
    return readStream(stream);
  }

  /// Reads a raw BIFF8 workbook stream.
  XlsxWorkbook readStream(Uint8List stream) {
    try {
      final plain = decryptXlsStream(stream, password: password);
      return _Run(this, plain, decrypted: !identical(plain, stream)).run();
    } on RangeError catch (e, st) {
      throw CorruptDocumentError(
        'Damaged Excel workbook.',
        cause: e,
        stackTrace: st,
      );
    }
  }
}

class _SheetInfo {
  _SheetInfo(this.offset, this.state, this.type, this.name);
  final int offset;
  final int state; // 0 visible, 1 hidden, 2 very hidden
  final int type; // 0 worksheet, 1 macro, 2 chart, 6 VB module
  final String name;
}

class _Run {
  _Run(this.owner, this.stream, {this.decrypted = false});

  final XlsReader owner;
  final Uint8List stream;

  /// The stream was decrypted by [decryptXlsStream]; its `FILEPASS` is
  /// already dealt with.
  final bool decrypted;
  ResourceLimits get limits => owner.limits;

  final warnings = <String>[];
  final _once = <String>{};
  final styles = XlsStyleBuilder();
  final sheetInfos = <_SheetInfo>[];
  var sst = const <String>[];
  var date1904 = false;
  var damaged = 0;
  var totalCells = 0;

  /// `MSODRAWINGGROUP` payloads (the picture table lives there).
  final _drawingGroup = <Uint8List>[];
  OdBlipStore? _blips;
  final media = <String, Uint8List>{};
  final _mediaByBlip = <int, String>{};

  void warnOnce(String message) {
    if (_once.add(message)) warnings.add(message);
  }

  XlsxWorkbook run() {
    _readGlobals();
    final sheets = <XlsxSheet>[];
    for (final info in sheetInfos) {
      final hidden = info.state != 0;
      if (info.type == 2) {
        warnOnce('Chart sheet "${info.name}" is not rendered.');
        continue;
      }
      if (info.type != 0) {
        warnOnce('Sheet "${info.name}" (macro or module) is skipped.');
        continue;
      }
      if (hidden && !owner.includeHidden) continue;
      final sheet = _readSheet(info, sheets.length, hidden);
      if (sheet != null) sheets.add(sheet);
    }
    if (damaged > 0) {
      warnings.add('Skipped $damaged damaged or truncated records.');
    }
    return XlsxWorkbook(
      sheets: sheets,
      styles: styles.build(),
      sharedStrings: sst,
      date1904: date1904,
      warnings: warnings,
      media: media,
    );
  }

  // ---- globals --------------------------------------------------------

  void _readGlobals() {
    final reader = BiffReader(stream);
    final first = reader.next();
    if (first == null) {
      throw const CorruptDocumentError('The Excel workbook stream is empty.');
    }
    if (first.id == BiffId.bof2 ||
        first.id == BiffId.bof3 ||
        first.id == BiffId.bof4) {
      throw const UnsupportedFormatError(
        'Excel 95 (BIFF5/7) is not supported (BIFF2-4 file).',
      );
    }
    if (first.id != BiffId.bof || first.data.length < 4) {
      throw const CorruptDocumentError('The workbook does not start with BOF.');
    }
    final version = first.data[0] | (first.data[1] << 8);
    final kind = first.data[2] | (first.data[3] << 8);
    if (version < 0x0600) {
      throw const UnsupportedFormatError('Excel 95 (BIFF5/7) is not supported');
    }
    if (version > 0x0600) {
      throw UnsupportedFormatError(
        'Unknown Excel BIFF version 0x${version.toRadixString(16)}.',
      );
    }
    if (kind != 0x0005) {
      throw const CorruptDocumentError('The workbook has no globals stream.');
    }
    var sawEof = false;
    while (true) {
      final r = reader.next();
      if (r == null) break;
      if (r.id == BiffId.eof) {
        sawEof = true;
        break;
      }
      try {
        _globalRecord(r);
      } on RangeError {
        damaged++;
      }
    }
    if (!sawEof || reader.truncated) {
      warnings.add('The workbook globals are truncated.');
    }
  }

  void _globalRecord(BiffRecord r) {
    switch (r.id) {
      case BiffId.filePass:
        if (decrypted) break;
        // Unreachable for a stream that went through decryptXlsStream, kept
        // as a guard. wEncryptionType: 0 XOR obfuscation, 1 RC4 / CryptoAPI.
        final type = r.data.length >= 2 ? r.data[0] | (r.data[1] << 8) : 1;
        if (type == 0) {
          throw const UnsupportedFormatError(
            'Excel files with XOR obfuscation are not supported.',
          );
        }
        throw const PasswordRequiredError();
      case BiffId.codePage:
        break; // BIFF8 strings are Unicode; nothing to apply.
      case BiffId.dateMode:
        date1904 = r.data.length >= 2 && (r.data[0] | (r.data[1] << 8)) == 1;
      case BiffId.boundSheet:
        final cur = BiffCursor.of(r);
        final pos = cur.u32();
        final state = cur.u8() & 0x03;
        final type = cur.u8();
        sheetInfos.add(_SheetInfo(pos, state, type, cur.shortString()));
      case BiffId.sst:
        final result = parseSst(r);
        sst = result.strings;
        if (result.truncated) damaged++;
      case BiffId.font:
        styles.addFont(r);
      case BiffId.format:
        styles.addFormat(r);
      case BiffId.xf:
        styles.addXf(r);
      case BiffId.palette:
        styles.addPalette(r);
      case BiffId.msoDrawingGroup:
        _drawingGroup.add(r.joined);
    }
  }

  // ---- worksheets -----------------------------------------------------

  XlsxSheet? _readSheet(_SheetInfo info, int index, bool hidden) {
    if (info.offset < 0 || info.offset + 4 > stream.length) {
      warnings.add('Sheet "${info.name}" is outside the workbook stream.');
      return null;
    }
    final reader = BiffReader(stream, info.offset);
    final bof = reader.next();
    if (bof == null ||
        bof.id != BiffId.bof ||
        bof.data.length < 4 ||
        (bof.data[2] | (bof.data[3] << 8)) != 0x0010) {
      warnings.add('Sheet "${info.name}" has no worksheet BOF.');
      return null;
    }
    final s = _SheetState(info.name);
    var depth = 1; // nested BOF..EOF are chart substreams
    while (depth > 0) {
      final r = reader.next();
      if (r == null) {
        damaged++;
        break;
      }
      if (r.id == BiffId.bof) {
        depth++;
        warnOnce('Charts are not rendered.');
        continue;
      }
      if (r.id == BiffId.eof) {
        depth--;
        continue;
      }
      if (depth > 1) continue;
      try {
        _sheetRecord(s, r);
      } on RangeError {
        damaged++;
      }
    }
    return _finishSheet(s, info, index, hidden);
  }

  void _sheetRecord(_SheetState s, BiffRecord r) {
    switch (r.id) {
      case BiffId.row:
        _row(s, r.data);
      case BiffId.colInfo:
        _colInfo(s, r.data);
      case BiffId.defColWidth:
        s.defColWidth = r.data[0] | (r.data[1] << 8);
      case BiffId.defaultRowHeight:
        if (r.data.length >= 4) {
          s.defRowHeightPt = (r.data[2] | (r.data[3] << 8)) / 20.0;
        }
      case BiffId.labelSst:
        final c = LeCursor(r.data);
        final row = c.u16(), col = c.u16(), xf = c.u16(), i = c.u32();
        s.pendingString = null;
        if (i < sst.length) {
          _put(s, row, col, xf, rawValue: '$i', type: 's');
        } else {
          warnOnce('Shared string index out of range was ignored.');
          _put(s, row, col, xf);
        }
      case BiffId.label:
        final cur = BiffCursor.of(r);
        final row = cur.u16(), col = cur.u16(), xf = cur.u16();
        s.pendingString = null;
        _put(s, row, col, xf, text: cur.longString(), type: 'inlineStr');
      case BiffId.number:
        final c = LeCursor(r.data);
        final row = c.u16(), col = c.u16(), xf = c.u16();
        s.pendingString = null;
        _putNumber(s, row, col, xf, c.f64());
      case BiffId.rk:
        final c = LeCursor(r.data);
        final row = c.u16(), col = c.u16(), xf = c.u16();
        s.pendingString = null;
        _putNumber(s, row, col, xf, decodeRk(c.u32()));
      case BiffId.mulRk:
        final c = LeCursor(r.data);
        final row = c.u16();
        var col = c.u16();
        final n = (r.data.length - 6) ~/ 6;
        s.pendingString = null;
        for (var i = 0; i < n; i++) {
          final xf = c.u16();
          _putNumber(s, row, col + i, xf, decodeRk(c.u32()));
        }
      case BiffId.boolErr:
        final c = LeCursor(r.data);
        final row = c.u16(), col = c.u16(), xf = c.u16();
        final v = c.u8(), isError = c.u8();
        s.pendingString = null;
        _putBoolErr(s, row, col, xf, v, isError != 0);
      case BiffId.blank:
        final c = LeCursor(r.data);
        final row = c.u16(), col = c.u16(), xf = c.u16();
        s.pendingString = null;
        _put(s, row, col, xf);
      case BiffId.mulBlank:
        final c = LeCursor(r.data);
        final row = c.u16();
        final col = c.u16();
        final n = (r.data.length - 6) ~/ 2;
        s.pendingString = null;
        for (var i = 0; i < n; i++) {
          _put(s, row, col + i, c.u16());
        }
      case BiffId.formula:
        _formula(s, r.data);
      case BiffId.string:
        final pending = s.pendingString;
        if (pending != null) {
          s.pendingString = null;
          final text = BiffCursor.of(r).longString();
          final old = s.cells[pending.key];
          if (old != null) {
            s.cells[pending.key] = XlsxCell(
              ref: old.ref,
              col: old.col,
              row: old.row,
              rawValue: text,
              type: 'str',
              styleIndex: old.styleIndex,
            );
          }
        }
      case BiffId.mergeCells:
        _merges(s, r.joined);
      case BiffId.hlink:
        _hlink(s, r.joined);
      case BiffId.window2:
        if (r.data.length >= 2) {
          final f = r.data[0] | (r.data[1] << 8);
          s.showGrid = (f & 0x0002) != 0;
          s.frozen = (f & 0x0008) != 0;
        }
      case BiffId.pane:
        if (r.data.length >= 4) {
          s.paneX = r.data[0] | (r.data[1] << 8);
          s.paneY = r.data[2] | (r.data[3] << 8);
        }
      case BiffId.msoDrawing:
        s.drawing.add(r.joined);
    }
  }

  // ---- records --------------------------------------------------------

  void _row(_SheetState s, Uint8List d) {
    if (d.length < 16) return;
    final row = d[0] | (d[1] << 8);
    final miy = d[6] | (d[7] << 8);
    final flags = d[12] | (d[13] << 8);
    final hidden = (flags & 0x20) != 0;
    final heightPt = (miy & 0x7FFF) / 20.0;
    s.rowRecords.add(row);
    final unusual = (heightPt - 15.0).abs() > 0.01;
    if (hidden || (unusual && heightPt > 0)) {
      s.rowHeights.add(
        XlsxRowHeight(
          row: row,
          heightPt: heightPt > 0 ? heightPt : 15.0,
          hidden: hidden,
          customHeight: (flags & 0x40) != 0,
        ),
      );
    }
  }

  void _colInfo(_SheetState s, Uint8List d) {
    if (d.length < 10) return;
    final first = d[0] | (d[1] << 8);
    var last = d[2] | (d[3] << 8);
    final width = (d[4] | (d[5] << 8)) / 256.0;
    final flags = d[8] | (d[9] << 8);
    if (first > 255) return;
    if (last > 255) last = 255;
    if (last < first) return;
    s.colInfos.add(
      XlsxColumnWidth(
        minCol: first,
        maxCol: last,
        width: width,
        hidden: (flags & 0x01) != 0,
        customWidth: (flags & 0x02) != 0,
      ),
    );
  }

  void _formula(_SheetState s, Uint8List d) {
    final c = LeCursor(d);
    final row = c.u16(), col = c.u16(), xf = c.u16();
    s.pendingString = null;
    if (d.length < 14) return;
    // The cached result: an IEEE double, or 0xFFFF in the last two bytes
    // marks a typed value in the first byte.
    if (d[12] == 0xFF && d[13] == 0xFF) {
      switch (d[6]) {
        case 0: // string: the text is in the STRING record that follows
          if (_put(s, row, col, xf, rawValue: '', type: 'str')) {
            s.pendingString = (key: _key(col, row));
          }
        case 1:
          _putBoolErr(s, row, col, xf, d[8], false);
        case 2:
          _putBoolErr(s, row, col, xf, d[8], true);
        case 3:
          _put(s, row, col, xf, rawValue: '', type: 'str');
        default:
          _put(s, row, col, xf);
      }
    } else {
      _putNumber(s, row, col, xf, c.f64());
    }
  }

  void _merges(_SheetState s, Uint8List d) {
    if (d.length < 2) return;
    final declared = d[0] | (d[1] << 8);
    final fit = (d.length - 2) ~/ 8;
    final n = declared < fit ? declared : fit;
    for (var i = 0; i < n; i++) {
      final o = 2 + i * 8;
      final r0 = d[o] | (d[o + 1] << 8);
      final r1 = d[o + 2] | (d[o + 3] << 8);
      final c0 = d[o + 4] | (d[o + 5] << 8);
      final c1 = d[o + 6] | (d[o + 7] << 8);
      if (r1 < r0 || c1 < c0 || c0 > 255) continue;
      if (c0 == c1 && r0 == r1) continue;
      if (s.merges.length >= limits.maxMergedRanges) {
        throw limitBreach(
          'maxMergedRanges',
          s.merges.length + 1,
          limits.maxMergedRanges,
          'Worksheet "${s.name}" merged ranges',
        );
      }
      s.merges.add(
        MergeRange(
          minCol: c0,
          minRow: r0,
          maxCol: c1 > 255 ? 255 : c1,
          maxRow: r1,
        ),
      );
    }
  }

  void _hlink(_SheetState s, Uint8List d) {
    final link = parseHlink(d);
    if (link != null) s.hyperlinks.add(link);
  }

  // ---- cell storage ---------------------------------------------------

  static final List<String?> _letters = List.filled(256, null);

  String _key(int col, int row) =>
      '${_letters[col] ??= CellRef.colToLetters(col)}${row + 1}';

  /// Stores a cell; returns false when it is outside the BIFF8 grid.
  bool _put(
    _SheetState s,
    int row,
    int col,
    int xf, {
    String? rawValue,
    String? type,
    String? text,
  }) {
    if (col > 255) return false;
    final key = _key(col, row);
    final isNew = !s.cells.containsKey(key);
    if (isNew) {
      if (s.cells.length >= limits.maxTableCells) {
        throw limitBreach(
          'maxTableCells',
          s.cells.length + 1,
          limits.maxTableCells,
          'Worksheet "${s.name}" cells',
        );
      }
      if (totalCells + s.cells.length >= limits.maxSheetCells) {
        throw limitBreach(
          'maxSheetCells',
          totalCells + s.cells.length + 1,
          limits.maxSheetCells,
          'The workbook cells',
        );
      }
    }
    s.cells[key] = XlsxCell(
      ref: CellRef(col, row),
      col: col,
      row: row,
      rawValue: rawValue,
      type: type,
      styleIndex: xf,
      inlineText: text,
    );
    return true;
  }

  void _putNumber(_SheetState s, int row, int col, int xf, double v) {
    if (v.isNaN || v.isInfinite) {
      _put(s, row, col, xf, rawValue: '#NUM!', type: 'e');
    } else {
      _put(s, row, col, xf, rawValue: formatBiffNumber(v));
    }
  }

  void _putBoolErr(
    _SheetState s,
    int row,
    int col,
    int xf,
    int v,
    bool isError,
  ) {
    if (isError) {
      _put(s, row, col, xf, rawValue: biffErrors[v] ?? '#VALUE!', type: 'e');
    } else {
      _put(s, row, col, xf, rawValue: v != 0 ? '1' : '0', type: 'b');
    }
  }

  XlsxSheet _finishSheet(
    _SheetState s,
    _SheetInfo info,
    int index,
    bool hidden,
  ) {
    totalCells += s.cells.length;

    // Used range from the cells and merges that are really present.
    CellRange? used;
    for (final c in s.cells.values) {
      used = CellRange.grow(used, c.col, c.row);
    }
    for (final m in s.merges) {
      used = CellRange.grow(used, m.minCol, m.minRow);
      used = CellRange.grow(used, m.maxCol, m.maxRow);
    }

    // DEFCOLWIDTH: the default is 8 characters (shown as 8.43). A different
    // default applies to every column COLINFO does not cover.
    final widths = List<XlsxColumnWidth>.of(s.colInfos);
    if (s.defColWidth != null && s.defColWidth != 8) {
      final covered = List<bool>.filled(256, false);
      for (final w in s.colInfos) {
        for (var c = w.minCol; c <= w.maxCol && c < 256; c++) {
          covered[c] = true;
        }
      }
      final width = s.defColWidth! + 0.43;
      var c = 0;
      while (c < 256) {
        if (covered[c]) {
          c++;
          continue;
        }
        var e = c;
        while (e + 1 < 256 && !covered[e + 1]) {
          e++;
        }
        widths.add(XlsxColumnWidth(minCol: c, maxCol: e, width: width));
        c = e + 1;
      }
    }

    // DEFAULTROWHEIGHT: rows that hold cells but have no ROW record.
    final heights = List<XlsxRowHeight>.of(s.rowHeights);
    final def = s.defRowHeightPt;
    if (def != null && def > 0 && (def - 15.0).abs() > 0.01) {
      final withCells = <int>{for (final c in s.cells.values) c.row};
      for (final row in withCells) {
        if (!s.rowRecords.contains(row)) {
          heights.add(XlsxRowHeight(row: row, heightPt: def));
        }
      }
    }

    // A row with a ROW record has its height stored (also when it is the
    // default one): the viewer must not autofit it to wrapped text.
    final sized = {for (final h in heights) h.row};
    for (final row in s.rowRecords) {
      if (!sized.contains(row)) {
        heights.add(
          XlsxRowHeight(row: row, heightPt: 15.0, customHeight: true),
        );
      }
    }

    final frozen = s.frozen && (s.paneX > 0 || s.paneY > 0);
    final pictures = _pictures(s, info.name);
    return XlsxSheet(
      index: index,
      name: info.name,
      partPath: '',
      usedRange:
          used ?? const CellRange(minCol: 0, minRow: 0, maxCol: 0, maxRow: 0),
      cells: s.cells,
      merges: s.merges,
      columnWidths: widths,
      rowHeights: heights,
      hyperlinks: s.hyperlinks,
      showGridLines: s.showGrid,
      frozenCols: frozen ? s.paneX : 0,
      frozenRows: frozen ? s.paneY : 0,
      hidden: hidden,
      pictures: pictures,
    );
  }

  // ---- pictures (MSODRAWING / MSODRAWINGGROUP) -------------------------

  Uint8List _concat(List<Uint8List> parts) {
    if (parts.length == 1) return parts.first;
    final out = BytesBuilder(copy: false);
    for (final p in parts) {
      out.add(p);
    }
    return out.takeBytes();
  }

  /// The picture table of the workbook, read once.
  OdBlipStore get _blipStore {
    final cached = _blips;
    if (cached != null) return cached;
    var store = OdBlipStore.empty;
    if (_drawingGroup.isNotEmpty) {
      try {
        final buf = _concat(_drawingGroup);
        final records = OdRecords.read(buf, 0, buf.length);
        final bstore = OdRecords.find(records, OdType.bstoreContainer);
        if (bstore != null) store = OdBlipStore.read(bstore, null);
      } on Object {
        warnOnce('The picture table of the workbook could not be read.');
      }
    }
    return _blips = store;
  }

  /// The package path of picture [pib] (1-based), registering its bytes.
  String? _mediaPath(int pib) {
    final known = _mediaByBlip[pib];
    if (known != null) return known;
    final blip = _blipStore[pib];
    if (blip == null || blip.data.isEmpty) return null;
    final path = 'xl/media/image$pib.${blip.format.extension}';
    media[path] = blip.data;
    return _mediaByBlip[pib] = path;
  }

  /// The pictures of a sheet: shapes with a picture index and a sheet anchor.
  List<XlsxPicture> _pictures(_SheetState s, String sheetName) {
    if (s.drawing.isEmpty) return const [];
    final out = <XlsxPicture>[];
    try {
      final buf = _concat(s.drawing);
      final records = OdRecords.read(buf, 0, buf.length);
      final dg = OdRecords.find(records, OdType.dgContainer);
      if (dg == null) return const [];
      final drawing = OdDrawingParser(limits: OdLimits.from(limits)).parse(dg);
      var skipped = false;
      for (final shape in drawing.root.descendants) {
        if (shape.isGroup || shape.isDeleted || shape.isHidden) continue;
        final pib = shape.props.blipIndex;
        final anchor = shape.clientAnchor;
        if (pib == null || anchor == null || anchor.length < 18) continue;
        final path = _mediaPath(pib);
        if (path == null) {
          skipped = true;
          continue;
        }
        final c = LeCursor(anchor);
        c.u16(); // flags
        final col1 = c.u16(), dx1 = c.u16(), row1 = c.u16(), dy1 = c.u16();
        final col2 = c.u16(), dx2 = c.u16(), row2 = c.u16(), dy2 = c.u16();
        if (col1 > 255 || col2 > 255 || row2 < row1 || col2 < col1) continue;
        out.add(
          XlsxPicture(
            anchor: XlsxAnchor(
              fromCol: col1,
              fromRow: row1,
              fromColFrac: dx1 / 1024.0,
              fromRowFrac: dy1 / 256.0,
              toCol: col2,
              toRow: row2,
              toColFrac: dx2 / 1024.0,
              toRowFrac: dy2 / 256.0,
            ),
            imagePath: path,
          ),
        );
        if (out.length >= 2000) break;
      }
      if (skipped) {
        warnOnce('Some pictures of "$sheetName" could not be read.');
      }
    } on ResourceLimitError {
      rethrow;
    } on Object {
      warnOnce('The drawing of "$sheetName" could not be read.');
    }
    return out;
  }
}

class _SheetState {
  _SheetState(this.name);

  final String name;
  final cells = <String, XlsxCell>{};
  final merges = <MergeRange>[];
  final colInfos = <XlsxColumnWidth>[];
  final rowHeights = <XlsxRowHeight>[];
  final rowRecords = <int>{};
  final hyperlinks = <XlsxHyperlink>[];

  /// `MSODRAWING` payloads: together the sheet's OfficeArt drawing.
  final drawing = <Uint8List>[];
  int? defColWidth;
  double? defRowHeightPt;
  bool showGrid = true;
  bool frozen = false;
  int paneX = 0;
  int paneY = 0;

  /// The formula cell whose string result is the next `STRING` record.
  ({String key})? pendingString;
}

/// Decodes an `RK` number ([MS-XLS] 2.5.217): bit 0 = divide by 100, bit 1 =
/// a 30-bit signed integer, otherwise the top 30 bits of an IEEE double.
double decodeRk(int rk) {
  double v;
  if ((rk & 0x02) != 0) {
    v = (rk.toSigned(32) >> 2).toDouble();
  } else {
    final bd = ByteData(8);
    bd.setUint32(4, rk & 0xFFFFFFFC, Endian.little);
    v = bd.getFloat64(0, Endian.little);
  }
  return (rk & 0x01) != 0 ? v / 100.0 : v;
}

/// The text for a cell number: integers without a fraction, otherwise the
/// shortest round-trip representation.
String formatBiffNumber(double v) {
  if (v == v.truncateToDouble() && v.abs() < 1e15) {
    return v.toInt().toString();
  }
  return v.toString();
}

/// Parses an `HLINK` record ([MS-XLS] 2.4.140): the range, the flags and the
/// display text, URL / file target and in-workbook location. Returns `null`
/// when the record is too damaged to give a range.
XlsxHyperlink? parseHlink(Uint8List d) {
  if (d.length < 32) return null;
  final c = LeCursor(d);
  final r0 = c.u16(), r1 = c.u16(), c0 = c.u16(), c1 = c.u16();
  String? display, target, location;
  try {
    c.skip(16); // hlinkClsid
    c.u32(); // streamVersion
    final flags = c.u32();
    String hlString() {
      final cch = c.u32();
      if (cch > c.remaining ~/ 2) throw RangeError('hyperlink string');
      final s = decodeUtf16Le(c.take(cch * 2), 0, cch);
      final nul = s.indexOf('\u0000');
      return nul < 0 ? s : s.substring(0, nul);
    }

    if ((flags & 0x10) != 0) display = hlString();
    if ((flags & 0x80) != 0) hlString(); // target frame
    if ((flags & 0x01) != 0) {
      if ((flags & 0x100) != 0) {
        target = hlString();
      } else {
        target = _readMoniker(c);
      }
    }
    if ((flags & 0x08) != 0) location = hlString();
  } on RangeError {
    // Keep what was read.
  }
  if (target == null && location == null) return null;
  return XlsxHyperlink(
    minCol: c0,
    minRow: r0,
    maxCol: c1 > 255 ? 255 : c1,
    maxRow: r1,
    target: target,
    location: location,
    display: display,
  );
}

const List<int> _urlMonikerGuid = [
  0xE0, 0xC9, 0xEA, 0x79, 0xF9, 0xBA, 0xCE, 0x11, //
  0x8C, 0x82, 0x00, 0xAA, 0x00, 0x4B, 0xA9, 0x0B,
];
const List<int> _fileMonikerGuid = [
  0x03, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, //
  0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46,
];

bool _sameBytes(Uint8List a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String? _readMoniker(LeCursor c) {
  final clsid = c.take(16);
  if (_sameBytes(clsid, _urlMonikerGuid)) {
    final length = c.u32();
    final data = c.take(length);
    // A null-terminated UTF-16 URL, optionally followed by a serial GUID.
    final units = <int>[];
    for (var i = 0; i + 1 < data.length; i += 2) {
      final u = data[i] | (data[i + 1] << 8);
      if (u == 0) break;
      units.add(u);
    }
    return String.fromCharCodes(units);
  }
  if (_sameBytes(clsid, _fileMonikerGuid)) {
    final up = c.u16(); // cAnti: number of ".." directory levels
    final ansiLen = c.u32();
    final ansi = c.take(ansiLen);
    c.skip(2 + 2 + 20); // endServer, version, reserved
    final unicodeTotal = c.u32();
    var path = decodeCp1252(
      ansi.isNotEmpty && ansi.last == 0
          ? Uint8List.sublistView(ansi, 0, ansi.length - 1)
          : ansi,
    );
    if (unicodeTotal > 0) {
      final bytes = c.u32();
      c.u16(); // usKeyValue
      final raw = c.take(bytes);
      final u = decodeUtf16Le(raw, 0, bytes ~/ 2);
      if (u.isNotEmpty) path = u;
    }
    return '${'..\\' * up}$path';
  }
  return null;
}
