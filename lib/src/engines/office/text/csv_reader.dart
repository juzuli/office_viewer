import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import '../limits.dart';
import '../ooxml/xlsx/cell_ref.dart';
import '../ooxml/xlsx/xlsx_models.dart';
import '../ooxml/xlsx/xlsx_styles.dart';
import 'encoding.dart';

/// The result of reading a CSV/TSV file.
class CsvResult {
  const CsvResult({
    required this.workbook,
    required this.delimiter,
    required this.encoding,
    required this.truncated,
    required this.rows,
    required this.columns,
  });

  /// One sheet named after the file.
  final XlsxWorkbook workbook;

  /// The field delimiter that was used (one character).
  final String delimiter;
  final TextEncoding encoding;

  /// The file held more cells than `ResourceLimits.maxSheetCells`; only the
  /// first ones are shown (see [CsvReader.truncatedNotice]).
  final bool truncated;

  /// Records and widest record that were read (after any truncation).
  final int rows;
  final int columns;
}

/// Reads CSV and TSV ([RFC 4180] plus the usual spreadsheet leniencies) into
/// the [XlsxWorkbook] IR, so a CSV file shares the XLSX tile painter.
///
/// * The encoding is detected ([decodeText]).
/// * The delimiter is sniffed from the first 64 KB (`,` `;` tab `|`), quote
///   aware; a `.tsv` name forces tab.
/// * Every field is **text**: a leading `=` is shown literally and nothing is
///   evaluated. A field that is a plain number (`-12.5`, `1e3`, and `3,14`
///   when the delimiter is not a comma) is right aligned, but its text is kept
///   exactly as written (`007` stays `007`).
/// * Ragged rows are fine: missing cells are blank.
/// * At `ResourceLimits.maxSheetCells` the file is **truncated**: the sheet
///   name gets the suffix [truncatedSuffix], the last row is a notice
///   ([truncatedNotice]) and the workbook carries a warning. Q17 of the
///   roadmap: a huge CSV is shown in part instead of failing.
class CsvReader {
  const CsvReader({this.limits = ResourceLimits.defaults});

  final ResourceLimits limits;

  static const String truncatedSuffix = ' (truncated)';

  /// The banner row appended below the last row that was read.
  static String truncatedNotice(int rows) =>
      'Showing the first $rows rows. The file has more data than this '
      'viewer shows.';

  /// Bytes of text the delimiter sniffer looks at.
  static const int sniffBytes = 64 * 1024;

  /// Hard cap on the width of a sheet (the sheet index packs columns into 15
  /// bits).
  static const int maxColumns = 16384;

  CsvResult read(Uint8List bytes, {String? fileName}) {
    final decoded = decodeText(bytes);
    return readText(
      decoded.text,
      fileName: fileName,
      encoding: decoded.encoding,
    );
  }

  CsvResult readText(
    String text, {
    String? fileName,
    TextEncoding encoding = TextEncoding.utf8,
  }) {
    final lower = fileName?.toLowerCase() ?? '';
    final delimiter = lower.endsWith('.tsv') ? '\t' : sniffDelimiter(text);
    final decimalComma = delimiter != ',';

    final cells = <String, XlsxCell>{};
    final widths = <int, int>{};
    var rowCount = 0;
    var columns = 0;
    var truncated = false;
    var stored = 0;
    final cap = limits.maxSheetCells;

    CsvParser.parse(text, delimiter, (record, row) {
      if (record.length > maxColumns) {
        // Wider than a spreadsheet can be: keep what fits.
        record = record.sublist(0, maxColumns);
      }
      for (var col = 0; col < record.length; col++) {
        final value = record[col];
        if (value.isEmpty) continue;
        if (stored >= cap) {
          truncated = true;
          if (record.length > columns) columns = record.length;
          rowCount = row + 1; // the partly read record stays
          return false;
        }
        stored++;
        final numeric = isPlainNumber(value, decimalComma: decimalComma);
        cells[_key(col, row)] = XlsxCell(
          ref: CellRef(col, row),
          col: col,
          row: row,
          type: 'inlineStr',
          inlineText: value,
          styleIndex: numeric ? _numericXf : _textXf,
        );
        if (row < 500) {
          final longest = _longestLine(value);
          if (longest > (widths[col] ?? 0)) widths[col] = longest;
        }
      }
      if (record.length > columns) columns = record.length;
      rowCount = row + 1;
      return true;
    });

    var sheetName = _sheetName(fileName);
    if (truncated) {
      sheetName = '$sheetName$truncatedSuffix';
      cells[_key(0, rowCount)] = XlsxCell(
        ref: CellRef(0, rowCount),
        col: 0,
        row: rowCount,
        type: 'inlineStr',
        inlineText: truncatedNotice(rowCount),
        styleIndex: _noticeXf,
      );
    }
    final used = CellRange(
      minCol: 0,
      minRow: 0,
      maxCol: math.max(0, columns - 1),
      maxRow: math.max(0, (truncated ? rowCount : rowCount - 1)),
    );
    final sheet = XlsxSheet(
      index: 0,
      name: sheetName,
      partPath: '',
      usedRange: used,
      cells: cells,
      merges: const [],
      columnWidths: [
        for (final e in widths.entries)
          XlsxColumnWidth(
            minCol: e.key,
            maxCol: e.key,
            width: (e.value * 1.15 + 2).clamp(8.43, 60.0).toDouble(),
            customWidth: true,
          ),
      ],
      rowHeights: const [],
      truncated: truncated,
    );
    return CsvResult(
      workbook: XlsxWorkbook(
        sheets: [sheet],
        styles: _stylesheet(),
        sharedStrings: const [],
        date1904: false,
        warnings: [
          if (truncated)
            'The CSV file is larger than the $cap cell limit; only the first '
                '$rowCount rows are shown.',
        ],
      ),
      delimiter: delimiter,
      encoding: encoding,
      truncated: truncated,
      rows: rowCount,
      columns: columns,
    );
  }

  static String _key(int col, int row) =>
      '${CellRef.colToLetters(col)}${row + 1}';

  static int _longestLine(String s) {
    var best = 0, cur = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0x0A || c == 0x0D) {
        if (cur > best) best = cur;
        cur = 0;
      } else {
        cur++;
      }
    }
    return cur > best ? cur : best;
  }

  static String _sheetName(String? fileName) {
    var name = fileName ?? '';
    final slash = math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
    if (slash >= 0) name = name.substring(slash + 1);
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    name = name.trim();
    return name.isEmpty ? 'Sheet1' : name;
  }

  static const int _textXf = 0;
  static const int _numericXf = 1;
  static const int _noticeXf = 2;

  static XlsxStylesheet _stylesheet() => XlsxStylesheet(
    fonts: const [
      XlsxFont(name: 'Arial', sizePt: 10),
      XlsxFont(
        name: 'Arial',
        sizePt: 10,
        italic: true,
        color: Color(0xFFB00020),
      ),
    ],
    fills: XlsxStylesheet.empty.fills,
    borders: XlsxStylesheet.empty.borders,
    numFmts: const {},
    cellXfs: const [
      XlsxCellXf(),
      XlsxCellXf(hAlign: XlsxHorizontalAlign.right, applyAlignment: true),
      XlsxCellXf(fontId: 1),
    ],
  );

  /// Whether [s] is a plain decimal number: optional sign, digits with an
  /// optional fraction, optional exponent. With [decimalComma] a comma may be
  /// the decimal mark (`3,14`).
  static bool isPlainNumber(String s, {bool decimalComma = false}) {
    final t = s.trim();
    if (t.isEmpty || t.length > 40) return false;
    var i = 0;
    final n = t.length;
    if (t.codeUnitAt(0) == 0x2B || t.codeUnitAt(0) == 0x2D) i++;
    var digits = 0;
    while (i < n && _isDigit(t.codeUnitAt(i))) {
      i++;
      digits++;
    }
    if (i < n && (t[i] == '.' || (decimalComma && t[i] == ','))) {
      i++;
      while (i < n && _isDigit(t.codeUnitAt(i))) {
        i++;
        digits++;
      }
    }
    if (digits == 0) return false;
    if (i < n && (t[i] == 'e' || t[i] == 'E')) {
      i++;
      if (i < n && (t[i] == '+' || t[i] == '-')) i++;
      var exp = 0;
      while (i < n && _isDigit(t.codeUnitAt(i))) {
        i++;
        exp++;
      }
      if (exp == 0) return false;
    }
    return i == n;
  }

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
}

/// Picks the delimiter of [text] from its first [CsvReader.sniffBytes]
/// characters: the one among `,` `;` tab `|` that gives the most consistent
/// number of fields (at least two) over the first records, quote aware.
/// Defaults to a comma.
String sniffDelimiter(String text) {
  final sample = text.length > CsvReader.sniffBytes
      ? text.substring(0, CsvReader.sniffBytes)
      : text;
  final cut = sample.length < text.length;
  const candidates = [',', ';', '\t', '|'];
  var best = ',';
  var bestScore = 0.0;
  for (final d in candidates) {
    final counts = <int>[];
    CsvParser.parse(sample, d, (record, row) {
      counts.add(record.length);
      return counts.length < 100;
    });
    // A sample cut mid-record would skew the count of its last record.
    if (cut && counts.length > 1) counts.removeLast();
    if (counts.isEmpty) continue;
    final freq = <int, int>{};
    for (final c in counts) {
      freq[c] = (freq[c] ?? 0) + 1;
    }
    var mode = 0, modeN = 0;
    for (final e in freq.entries) {
      if (e.value > modeN || (e.value == modeN && e.key > mode)) {
        mode = e.key;
        modeN = e.value;
      }
    }
    if (mode < 2) continue;
    final consistency = modeN / counts.length;
    // More rows agreeing counts for more; a wider mode breaks ties.
    final score =
        consistency * (1 + math.log(counts.length + 1) / 10) + mode / 1000;
    if (score > bestScore + 1e-9) {
      bestScore = score;
      best = d;
    }
  }
  return best;
}

/// The RFC 4180 record parser.
///
/// Fields may be quoted (`"a,b"`, `""` for a quote, embedded newlines);
/// records end at `\n`, `\r\n` or `\r`; a quote inside an unquoted field is
/// literal; text after a closing quote up to the next delimiter is kept; an
/// unterminated quote runs to the end of the input. A trailing newline does
/// not create an extra record; a blank line is a record with one empty field.
abstract final class CsvParser {
  /// Parses [text], calling [onRecord] with each record (all fields, empty
  /// ones included) and its 0-based index. [onRecord] returns false to stop.
  static void parse(
    String text,
    String delimiter,
    bool Function(List<String> record, int index) onRecord,
  ) {
    final d = delimiter.codeUnitAt(0);
    final n = text.length;
    var i = 0;
    var index = 0;
    var record = <String>[];
    var pendingField = false; // a delimiter was just consumed
    while (i < n) {
      // Start of a field.
      final c = text.codeUnitAt(i);
      String field;
      if (c == 0x22) {
        final sb = StringBuffer();
        i++;
        var closed = false;
        while (i < n) {
          final q = text.indexOf('"', i);
          if (q < 0) {
            sb.write(text.substring(i));
            i = n;
            break;
          }
          sb.write(text.substring(i, q));
          if (q + 1 < n && text.codeUnitAt(q + 1) == 0x22) {
            sb.write('"');
            i = q + 2;
          } else {
            i = q + 1;
            closed = true;
            break;
          }
        }
        if (closed) {
          // Lenient: anything between the closing quote and the delimiter.
          final start = i;
          while (i < n) {
            final x = text.codeUnitAt(i);
            if (x == d || x == 0x0A || x == 0x0D) break;
            i++;
          }
          if (i > start) sb.write(text.substring(start, i));
        }
        field = sb.toString();
      } else {
        final start = i;
        while (i < n) {
          final x = text.codeUnitAt(i);
          if (x == d || x == 0x0A || x == 0x0D) break;
          i++;
        }
        field = text.substring(start, i);
      }
      record.add(field);
      pendingField = false;
      if (i >= n) break;
      final x = text.codeUnitAt(i);
      if (x == d) {
        i++;
        pendingField = true;
        if (i >= n) break; // trailing delimiter: one more empty field below
        continue;
      }
      // Record end.
      i++;
      if (x == 0x0D && i < n && text.codeUnitAt(i) == 0x0A) i++;
      if (!onRecord(record, index++)) return;
      record = <String>[];
    }
    if (pendingField) record.add('');
    if (record.isNotEmpty) onRecord(record, index);
  }

  /// All records of [text] (for tests and small inputs).
  static List<List<String>> records(String text, String delimiter) {
    final out = <List<String>>[];
    parse(text, delimiter, (r, _) {
      out.add(r);
      return true;
    });
    return out;
  }
}
