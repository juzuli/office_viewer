import 'dart:typed_data';

import '../../../errors.dart';
import '../fonts/font_families.dart';
import '../limits.dart';
import '../model/style.dart';
import '../ooxml/docx/docx_model.dart';
import '../ooxml/docx/docx_numbering.dart';
import '../ooxml/docx/docx_styles.dart';
import '../ooxml/theme/theme.dart';
import 'encoding.dart';

/// The result of reading a plain text file.
class TxtResult {
  const TxtResult({
    required this.document,
    required this.encoding,
    required this.lines,
  });

  final DocxDocument document;
  final TextEncoding encoding;

  /// Source lines (before long lines were chunked).
  final int lines;
}

/// Reads a plain text file into the [DocxDocument] IR, so it is paginated and
/// painted like any other document.
///
/// * The encoding is detected ([decodeText]).
/// * Binary data is refused: a NUL character, or more than 5% control
///   characters (other than tab, line feed, carriage return and form feed) in
///   the head, is [UnsupportedFormatError] (`binary data`).
/// * Newlines (`\r\n`, `\r`, `\n`) are normalised; a form feed starts a new
///   page; tabs expand to the next multiple of eight columns.
/// * One source line is one paragraph in the monospace family `OV Mono`, 10 pt,
///   on a US Letter page with 0.75 inch margins (84 columns). Long lines wrap
///   in the paginator. A line longer than [maxLineChars] (a minified file, a
///   10 MB single line) is **hard wrapped** into chunks of that many
///   characters (at a space when one is near), so no single paragraph is too
///   large to lay out.
class TxtReader {
  const TxtReader({this.limits = ResourceLimits.defaults});

  final ResourceLimits limits;

  /// Longest paragraph, in characters.
  static const int maxLineChars = 4096;

  static const double fontSizePt = 10;
  static const double pageWidthPt = 612;
  static const double pageHeightPt = 792;
  static const double marginPt = 54;

  /// Control characters that make a file binary when they exceed this share of
  /// the checked head.
  static const double controlRatio = 0.05;

  static const int _checkChars = 64 * 1024;

  TxtResult read(Uint8List bytes) {
    final decoded = decodeText(bytes);
    return readText(decoded.text, encoding: decoded.encoding);
  }

  TxtResult readText(String text, {TextEncoding encoding = TextEncoding.utf8}) {
    rejectBinary(text);

    const style = ComputedRunStyle(
      fontFamily: BundledFonts.mono,
      fontSizePt: fontSizePt,
    );
    const para = ComputedParaStyle(lineSpacingMultiple: 1.0);
    final body = <DocBodyBlock>[];
    var lines = 0;
    var pageBreak = false;

    void emit(String line) {
      final expanded = _expandTabs(line);
      if (expanded.length <= maxLineChars) {
        body.add(_paragraph(expanded, style, para, pageBreak));
        pageBreak = false;
        return;
      }
      var start = 0;
      while (start < expanded.length) {
        var end = start + maxLineChars;
        if (end >= expanded.length) {
          end = expanded.length;
        } else {
          // Prefer to break after a space close to the limit.
          final window = expanded.lastIndexOf(' ', end);
          if (window > end - 256 && window > start) end = window + 1;
        }
        body.add(
          _paragraph(expanded.substring(start, end), style, para, pageBreak),
        );
        pageBreak = false;
        start = end;
      }
    }

    final n = text.length;
    var i = 0;
    var any = false;
    while (i < n) {
      var j = i;
      while (j < n) {
        final c = text.codeUnitAt(j);
        if (c == 0x0A || c == 0x0D) break;
        j++;
      }
      lines++;
      any = true;
      final line = text.substring(i, j);
      if (line.contains('\f')) {
        final parts = line.split('\f');
        for (var k = 0; k < parts.length; k++) {
          if (k > 0) pageBreak = true;
          emit(parts[k]);
        }
      } else {
        emit(line);
      }
      if (j < n && text.codeUnitAt(j) == 0x0D) {
        j++;
        if (j < n && text.codeUnitAt(j) == 0x0A) j++;
      } else if (j < n) {
        j++;
      }
      i = j;
    }
    if (!any) body.add(_paragraph('', style, para, false));

    final theme = OfficeTheme.defaults;
    final doc = DocxDocument(
      body: body,
      sections: const [
        DocSection.withMargins(
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
          contentLeftPt: marginPt,
          contentTopPt: marginPt,
          contentRightPt: marginPt,
          contentBottomPt: marginPt,
        ),
      ],
      styles: DocxStyleSheet.empty(theme),
      numbering: DocxNumbering.empty,
      theme: theme,
    );
    return TxtResult(document: doc, encoding: encoding, lines: lines);
  }

  static DocParagraph _paragraph(
    String text,
    ComputedRunStyle style,
    ComputedParaStyle para,
    bool pageBreakBefore,
  ) => DocParagraph(
    runs: [DocRun(text: text, style: style)],
    paraStyle: para,
    pageBreakBefore: pageBreakBefore,
  );

  static String _expandTabs(String line) {
    if (!line.contains('\t')) return _stripControls(line);
    final sb = StringBuffer();
    var col = 0;
    for (var i = 0; i < line.length; i++) {
      final c = line.codeUnitAt(i);
      if (c == 0x09) {
        final pad = 8 - (col % 8);
        sb.write(' ' * pad);
        col += pad;
      } else {
        sb.writeCharCode(c);
        col++;
      }
    }
    return _stripControls(sb.toString());
  }

  static final RegExp _controls = RegExp(r'[\x00-\x08\x0B\x0E-\x1F\x7F]');

  static String _stripControls(String s) =>
      s.contains(_controls) ? s.replaceAll(_controls, '') : s;

  /// Throws [UnsupportedFormatError] (`binary data`) when [text] holds a NUL
  /// or mostly control characters.
  static void rejectBinary(String text) {
    if (text.contains('\u0000')) {
      throw const UnsupportedFormatError('binary data');
    }
    final n = text.length < _checkChars ? text.length : _checkChars;
    if (n == 0) return;
    var control = 0;
    for (var i = 0; i < n; i++) {
      final c = text.codeUnitAt(i);
      if (c < 0x20) {
        if (c != 0x09 && c != 0x0A && c != 0x0D && c != 0x0C) control++;
      } else if (c == 0x7F) {
        control++;
      }
    }
    if (control > n * controlRatio) {
      throw const UnsupportedFormatError('binary data');
    }
  }
}
