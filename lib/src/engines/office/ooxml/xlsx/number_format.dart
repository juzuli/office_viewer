import 'dart:ui';

/// Display text for a cell plus optional Excel section color hint.
class FormattedCellValue {
  const FormattedCellValue(this.text, {this.colorHint});

  final String text;
  final Color? colorHint;
}

/// Built-in Excel numFmtId → format code (subset of ECMA-376).
final Map<int, String> _builtInNumFmts = {
  0: 'General',
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  5: r'"$"#,##0_);("$"#,##0)',
  6: r'"$"#,##0_);[Red]("$"#,##0)',
  7: r'"$"#,##0.00_);("$"#,##0.00)',
  8: r'"$"#,##0.00_);[Red]("$"#,##0.00)',
  9: '0%',
  10: '0.00%',
  11: '0.00E+00',
  12: '# ?/?',
  13: '# ??/??',
  14: 'm/d/yy',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  19: 'h:mm:ss AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'm/d/yy h:mm',
  37: '#,##0_);(#,##0)',
  38: '#,##0_);[Red](#,##0)',
  39: '#,##0.00_);(#,##0.00)',
  40: '#,##0.00_);[Red](#,##0.00)',
  45: 'mm:ss',
  46: '[h]:mm:ss',
  47: 'mm:ss.0',
  49: '@',
};

const _hashes = '#######';
const _maxSerial1900 = 2958465; // 9999-12-31
const _serialOffset1904 = 1462;

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const _dayNames = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
];

// ---------------------------------------------------------------------------
// Parsed format model
// ---------------------------------------------------------------------------

enum _T {
  lit,
  zero,
  hash,
  qmark,
  dot,
  comma,
  percent,
  exp,
  slash,
  fixedDen,
  at,
  general,
  fill,
  year,
  monthOrMinute,
  month,
  minute,
  day,
  hour,
  sec,
  ampm,
  elapsed,
  frac,
}

class _Tok {
  _Tok(this.t, this.s, [this.n = 0]);

  _T t;

  /// Source text (literal text for [_T.lit]; unit letter for [_T.elapsed]).
  final String s;

  /// Run length for date tokens, digit count for [_T.frac].
  final int n;

  bool get isPlaceholder => t == _T.zero || t == _T.hash || t == _T.qmark;
}

class _Cond {
  const _Cond(this.op, this.operand);

  final String op;
  final double operand;

  bool test(double v) {
    switch (op) {
      case '<':
        return v < operand;
      case '>':
        return v > operand;
      case '<=':
        return v <= operand;
      case '>=':
        return v >= operand;
      case '=':
        return v == operand;
      default:
        return v != operand;
    }
  }
}

class _Section {
  _Section(this.toks, this.cond, this.color) {
    for (final t in toks) {
      switch (t.t) {
        case _T.year:
        case _T.month:
        case _T.day:
        case _T.hour:
        case _T.minute:
        case _T.sec:
        case _T.elapsed:
          isDate = true;
        case _T.ampm:
          isDate = true;
          hasAmPm = true;
        case _T.zero:
        case _T.hash:
        case _T.qmark:
          hasNum = true;
        case _T.at:
          hasText = true;
        case _T.frac:
          fracDigits = t.n;
        default:
          break;
      }
      if (t.t == _T.hour ||
          t.t == _T.minute ||
          t.t == _T.sec ||
          t.t == _T.ampm ||
          t.t == _T.elapsed) {
        hasTime = true;
      }
    }
  }

  final List<_Tok> toks;
  final _Cond? cond;
  final Color? color;
  bool isDate = false;
  bool hasNum = false;
  bool hasText = false;
  bool hasAmPm = false;
  bool hasTime = false;
  int fracDigits = 0;
}

class _ParsedFormat {
  _ParsedFormat(this.sections);

  final List<_Section> sections;

  /// Section used for text values, or null when the format has none.
  _Section? get textSection {
    if (sections.length >= 4) return sections[3];
    for (final s in sections) {
      if (s.hasText) return s;
    }
    return null;
  }
}

/// Decimal digits of a non-negative number: `0.d1d2d3… × 10^point`.
class _Dec {
  const _Dec(this.d, this.point);

  final List<int> d;
  final int point;

  bool get isZero => d.isEmpty;
}

class NumberFormat {
  const NumberFormat._();

  static final Map<String, _ParsedFormat> _cache = {};

  static String resolveCode(int numFmtId, Map<int, String> custom) {
    return custom[numFmtId] ?? _builtInNumFmts[numFmtId] ?? 'General';
  }

  static FormattedCellValue format({
    required Object? value,
    required String formatCode,
    required bool date1904,
    bool forceText = false,
  }) {
    final trimmed = formatCode.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'general') {
      return FormattedCellValue(_formatGeneral(value));
    }

    final parsed = _parse(formatCode);
    final numVal = forceText ? null : _asNumber(value);
    if (numVal == null) {
      final text = value?.toString() ?? '';
      final sec = parsed.textSection;
      if (sec == null) return FormattedCellValue(text);
      return FormattedCellValue(_renderText(sec, text), colorHint: sec.color);
    }

    final pick = _pickNumeric(parsed.sections, numVal);
    final sec = pick.section;
    if (sec.toks.isEmpty) return FormattedCellValue('', colorHint: sec.color);
    if (sec.isDate) {
      return FormattedCellValue(
        _renderDate(sec, pick.abs ? numVal.abs() : numVal, date1904),
        colorHint: sec.color,
      );
    }
    if (sec.hasText && !sec.hasNum) {
      return FormattedCellValue(
        _renderText(sec, _formatGeneral(numVal)),
        colorHint: sec.color,
      );
    }
    return FormattedCellValue(
      _renderNumber(sec, numVal, negSign: numVal < 0 && !pick.abs),
      colorHint: sec.color,
    );
  }

  // -------------------------------------------------------------------------
  // General
  // -------------------------------------------------------------------------

  static String _formatGeneral(Object? value) {
    if (value == null) return '';
    if (value is num) return _generalNumber(value.toDouble());
    return value.toString();
  }

  /// Excel's General display: fits the value in about 11 characters,
  /// switching to scientific notation when the number does not fit.
  static String _generalNumber(double v) {
    if (v.isNaN || v.isInfinite) return '#NUM!';
    if (v == 0) return '0';
    final sign = v < 0 ? '-' : '';
    final dec = _decimalOf(v.abs());
    final e10 = dec.point - 1;

    if (e10 >= -4 && e10 <= 10) {
      final places = e10 < 0 ? 9 : (e10 >= 9 ? 0 : 9 - e10);
      final r = _roundDec(dec, places);
      if (r.point <= 11) {
        final (ip, fp) = _parts(r, places);
        final fpt = _trimRight(fp, '0');
        final intStr = ip.isEmpty ? '0' : ip;
        return '$sign$intStr${fpt.isEmpty ? '' : '.$fpt'}';
      }
    }

    // Scientific: 'd.ddddE+xx' within 11 characters.
    var exp = e10;
    var places = 7 - (exp.abs() >= 100 ? 3 : 2);
    var mant = _roundDec(_Dec(dec.d, 1), places);
    if (mant.point > 1) {
      // 9.99999… rounded up to 10.
      exp += 1;
      mant = const _Dec([1], 1);
      places = 7 - (exp.abs() >= 100 ? 3 : 2);
    }
    final (ip, fp) = _parts(mant, places);
    final fpt = _trimRight(fp, '0');
    final expStr = exp.abs().toString().padLeft(2, '0');
    return '$sign${ip.isEmpty ? '0' : ip}${fpt.isEmpty ? '' : '.$fpt'}'
        'E${exp < 0 ? '-' : '+'}$expStr';
  }

  static String _trimRight(String s, String ch) {
    var end = s.length;
    while (end > 0 && s[end - 1] == ch) {
      end--;
    }
    return s.substring(0, end);
  }

  static double? _asNumber(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Decimal arithmetic (Excel rounds on the 15-significant-digit value)
  // -------------------------------------------------------------------------

  static _Dec _decimalOf(double a) {
    if (a == 0 || a.isNaN || a.isInfinite) return const _Dec([], 0);
    final s = a.toStringAsPrecision(15);
    var mant = s;
    var exp = 0;
    final ei = s.indexOf('e');
    if (ei >= 0) {
      mant = s.substring(0, ei);
      exp = int.parse(s.substring(ei + 1));
    }
    final dot = mant.indexOf('.');
    final ip = dot < 0 ? mant : mant.substring(0, dot);
    final fp = dot < 0 ? '' : mant.substring(dot + 1);
    var digits = ip + fp;
    var point = ip.length + exp;
    var lead = 0;
    while (lead < digits.length && digits[lead] == '0') {
      lead++;
    }
    digits = digits.substring(lead);
    point -= lead;
    digits = _trimRight(digits, '0');
    if (digits.isEmpty) return const _Dec([], 0);
    return _Dec([for (final c in digits.codeUnits) c - 0x30], point);
  }

  /// Rounds half away from zero to [places] decimal places.
  static _Dec _roundDec(_Dec x, int places) {
    if (x.isZero) return x;
    final keep = x.point + places;
    if (keep < 0) return const _Dec([], 0);
    if (keep >= x.d.length) return x;
    final up = x.d[keep] >= 5;
    final d = x.d.sublist(0, keep);
    var point = x.point;
    if (up) {
      var i = keep - 1;
      while (i >= 0) {
        if (d[i] == 9) {
          d[i] = 0;
          i--;
        } else {
          d[i]++;
          break;
        }
      }
      if (i < 0) {
        d.insert(0, 1);
        point++;
      }
    }
    while (d.isNotEmpty && d.last == 0) {
      d.removeLast();
    }
    if (d.isEmpty) return const _Dec([], 0);
    return _Dec(d, point);
  }

  /// Splits a rounded [_Dec] into integer digits (no leading zeros) and
  /// exactly [places] fraction digits.
  static (String, String) _parts(_Dec x, int places) {
    final sb = x.d.join();
    String ip;
    String fp;
    if (x.isZero) {
      ip = '';
      fp = '';
    } else if (x.point <= 0) {
      ip = '';
      fp = '0' * (-x.point) + sb;
    } else {
      ip = sb.length >= x.point
          ? sb.substring(0, x.point)
          : sb + '0' * (x.point - sb.length);
      fp = sb.length > x.point ? sb.substring(x.point) : '';
    }
    fp = fp.padRight(places, '0');
    if (fp.length > places) fp = fp.substring(0, places);
    return (ip, fp);
  }

  // -------------------------------------------------------------------------
  // Parsing
  // -------------------------------------------------------------------------

  static _ParsedFormat _parse(String code) {
    final hit = _cache[code];
    if (hit != null) return hit;
    final sections = <_Section>[];
    for (final raw in _splitSections(code)) {
      final conds = <_Cond>[];
      final toks = _tokenize(raw, conds);
      _resolveDateTokens(toks);
      sections.add(
        _Section(toks, conds.isEmpty ? null : conds.first, _sectionColor(raw)),
      );
    }
    final parsed = _ParsedFormat(sections);
    if (_cache.length > 512) _cache.clear();
    _cache[code] = parsed;
    return parsed;
  }

  static List<String> _splitSections(String code) {
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    var inBracket = false;
    for (var i = 0; i < code.length; i++) {
      final ch = code[i];
      if (inQuotes) {
        buf.write(ch);
        if (ch == '"') inQuotes = false;
        continue;
      }
      if (ch == '\\' && i + 1 < code.length) {
        buf
          ..write(ch)
          ..write(code[i + 1]);
        i++;
        continue;
      }
      if (ch == '"') {
        inQuotes = true;
        buf.write(ch);
        continue;
      }
      if (ch == '[') inBracket = true;
      if (ch == ']') inBracket = false;
      if (ch == ';' && !inBracket) {
        out.add(buf.toString());
        buf.clear();
        continue;
      }
      buf.write(ch);
    }
    out.add(buf.toString());
    return out;
  }

  static final RegExp _condRe = RegExp(
    r'^(<=|>=|<>|<|>|=)\s*(-?[0-9]*\.?[0-9]+(?:[eE][+-]?[0-9]+)?)$',
  );
  static final RegExp _elapsedRe = RegExp(
    r'^(h+|m+|s+)$',
    caseSensitive: false,
  );

  static List<_Tok> _tokenize(String sec, List<_Cond> conds) {
    final out = <_Tok>[];
    final n = sec.length;
    var i = 0;
    while (i < n) {
      final ch = sec[i];
      switch (ch) {
        case '"':
          var j = sec.indexOf('"', i + 1);
          if (j < 0) j = n;
          out.add(_Tok(_T.lit, sec.substring(i + 1, j)));
          i = j + 1;
        case r'\':
          if (i + 1 < n) out.add(_Tok(_T.lit, sec[i + 1]));
          i += 2;
        case '_':
          if (i + 1 < n) out.add(_Tok(_T.lit, ' '));
          i += 2;
        case '*':
          out.add(_Tok(_T.fill, ''));
          i += 2;
        case '[':
          final j = sec.indexOf(']', i + 1);
          if (j < 0) {
            out.add(_Tok(_T.lit, ch));
            i++;
          } else {
            _bracket(sec.substring(i + 1, j), out, conds);
            i = j + 1;
          }
        case '0':
          out.add(_Tok(_T.zero, ch));
          i++;
        case '#':
          out.add(_Tok(_T.hash, ch));
          i++;
        case '?':
          out.add(_Tok(_T.qmark, ch));
          i++;
        case '.':
          out.add(_Tok(_T.dot, ch));
          i++;
        case ',':
          out.add(_Tok(_T.comma, ch));
          i++;
        case '%':
          out.add(_Tok(_T.percent, ch));
          i++;
        case '/':
          out.add(_Tok(_T.slash, ch));
          i++;
        case '@':
          out.add(_Tok(_T.at, ch));
          i++;
        case 'E' || 'e':
          if (i + 1 < n && (sec[i + 1] == '+' || sec[i + 1] == '-')) {
            out.add(_Tok(_T.exp, sec.substring(i, i + 2)));
            i += 2;
          } else {
            out.add(_Tok(_T.lit, ch));
            i++;
          }
        case 'G' || 'g':
          if (sec.length >= i + 7 &&
              sec.substring(i, i + 7).toLowerCase() == 'general') {
            out.add(_Tok(_T.general, 'General'));
            i += 7;
          } else {
            out.add(_Tok(_T.lit, ch));
            i++;
          }
        case 'A' || 'a':
          final rest = sec.substring(i).toLowerCase();
          if (rest.startsWith('am/pm')) {
            out.add(_Tok(_T.ampm, sec.substring(i, i + 5)));
            i += 5;
          } else if (rest.startsWith('a/p')) {
            out.add(_Tok(_T.ampm, sec.substring(i, i + 3)));
            i += 3;
          } else {
            out.add(_Tok(_T.lit, ch));
            i++;
          }
        case 'y' || 'Y' || 'm' || 'M' || 'd' || 'D' || 'h' || 'H':
        case 's' || 'S':
          final lower = ch.toLowerCase();
          var j = i;
          while (j < n && sec[j].toLowerCase() == lower) {
            j++;
          }
          final run = j - i;
          final type = switch (lower) {
            'y' => _T.year,
            'm' => _T.monthOrMinute,
            'd' => _T.day,
            'h' => _T.hour,
            _ => _T.sec,
          };
          out.add(_Tok(type, sec.substring(i, j), run));
          i = j;
        default:
          if (ch.codeUnitAt(0) >= 0x31 &&
              ch.codeUnitAt(0) <= 0x39 &&
              out.isNotEmpty &&
              out.last.t == _T.slash) {
            var j = i;
            while (j < n &&
                sec.codeUnitAt(j) >= 0x30 &&
                sec.codeUnitAt(j) <= 0x39) {
              j++;
            }
            out.add(_Tok(_T.fixedDen, sec.substring(i, j)));
            i = j;
          } else {
            out.add(_Tok(_T.lit, ch));
            i++;
          }
      }
    }
    return out;
  }

  static void _bracket(String content, List<_Tok> out, List<_Cond> conds) {
    final c = content.trim();
    final cm = _condRe.firstMatch(c);
    if (cm != null) {
      conds.add(_Cond(cm.group(1)!, double.parse(cm.group(2)!)));
      return;
    }
    if (_elapsedRe.hasMatch(c)) {
      out.add(_Tok(_T.elapsed, c[0].toLowerCase(), c.length));
      return;
    }
    if (c.startsWith(r'$')) {
      final text = c.substring(1);
      final dash = text.indexOf('-');
      final cur = dash < 0 ? text : text.substring(0, dash);
      if (cur.isNotEmpty) out.add(_Tok(_T.lit, cur));
    }
    // Colours, locale ids and other brackets render nothing.
  }

  static bool _isSkippable(_Tok t) => t.t == _T.lit || t.t == _T.fill;

  static bool _isHourLike(_Tok t) =>
      t.t == _T.hour || (t.t == _T.elapsed && t.s == 'h');

  static bool _isSecLike(_Tok t) =>
      t.t == _T.sec || (t.t == _T.elapsed && t.s == 's');

  /// Decides month vs. minute for `m`/`mm` and folds `ss.00` into one token.
  static void _resolveDateTokens(List<_Tok> toks) {
    for (var i = 0; i < toks.length; i++) {
      final t = toks[i];
      if (t.t != _T.monthOrMinute) continue;
      if (t.n > 2) {
        t.t = _T.month;
        continue;
      }
      var k = i - 1;
      while (k >= 0 && _isSkippable(toks[k])) {
        k--;
      }
      var minute = k >= 0 && _isHourLike(toks[k]);
      if (!minute) {
        k = i + 1;
        while (k < toks.length && _isSkippable(toks[k])) {
          k++;
        }
        minute = k < toks.length && _isSecLike(toks[k]);
      }
      t.t = minute ? _T.minute : _T.month;
    }
    for (var i = 0; i + 2 < toks.length; i++) {
      if (_isSecLike(toks[i]) &&
          toks[i + 1].t == _T.dot &&
          toks[i + 2].t == _T.zero) {
        var j = i + 2;
        while (j < toks.length && toks[j].t == _T.zero) {
          j++;
        }
        final digits = j - (i + 2);
        toks.replaceRange(i + 1, j, [_Tok(_T.frac, '', digits)]);
      }
    }
  }

  static Color? _sectionColor(String section) {
    final m = RegExp(
      r'\[(Black|Blue|Cyan|Green|Magenta|Red|White|Yellow)\]',
      caseSensitive: false,
    ).firstMatch(section);
    if (m == null) return null;
    switch (m.group(1)!.toLowerCase()) {
      case 'black':
        return const Color(0xFF000000);
      case 'blue':
        return const Color(0xFF0000FF);
      case 'cyan':
        return const Color(0xFF00FFFF);
      case 'green':
        return const Color(0xFF00FF00);
      case 'magenta':
        return const Color(0xFFFF00FF);
      case 'red':
        return const Color(0xFFFF0000);
      case 'white':
        return const Color(0xFFFFFFFF);
      case 'yellow':
        return const Color(0xFFFFFF00);
      default:
        return null;
    }
  }

  // -------------------------------------------------------------------------
  // Section selection
  // -------------------------------------------------------------------------

  static ({_Section section, bool abs}) _pickNumeric(
    List<_Section> all,
    double v,
  ) {
    final n = all.length < 3 ? all.length : 3;
    final s1 = all[0];
    final s2 = n >= 2 ? all[1] : null;
    final s3 = n >= 3 ? all[2] : null;
    final c1 = s1.cond;
    final c2 = s2?.cond;

    if (c1 == null && c2 == null) {
      if (s2 == null) return (section: s1, abs: false);
      if (v < 0) return (section: s2, abs: true);
      if (v == 0 && s3 != null) return (section: s3, abs: false);
      return (section: s1, abs: false);
    }

    if (s2 == null) return (section: s1, abs: false);
    if (c1 != null ? c1.test(v) : !c2!.test(v)) {
      return (section: s1, abs: false);
    }
    if (c2 != null) {
      if (c2.test(v)) return (section: s2, abs: false);
      return (section: s3 ?? s1, abs: false);
    }
    // First section has a condition, second has none.
    if (s3 == null) return (section: s2, abs: false);
    return (section: v < 0 ? s2 : s3, abs: false);
  }

  // -------------------------------------------------------------------------
  // Text rendering
  // -------------------------------------------------------------------------

  static String _renderText(_Section s, String text) {
    final sb = StringBuffer();
    for (final t in s.toks) {
      switch (t.t) {
        case _T.at || _T.general:
          sb.write(text);
        case _T.fill:
          break;
        case _T.lit:
          sb.write(t.s);
        default:
          break;
      }
    }
    return sb.toString();
  }

  // -------------------------------------------------------------------------
  // Number rendering
  // -------------------------------------------------------------------------

  static String _renderNumber(_Section s, double v, {required bool negSign}) {
    if (v.isNaN || v.isInfinite) return '#NUM!';
    final toks = s.toks;
    final absV = v.abs();
    final expIdx = toks.indexWhere((t) => t.t == _T.exp);
    final hasSlash = toks.any((t) => t.t == _T.slash);
    if (hasSlash && expIdx < 0 && s.hasNum) {
      return _renderFraction(s, absV, negSign: negSign);
    }
    final mantEnd = expIdx < 0 ? toks.length : expIdx;

    var firstPh = -1;
    for (var i = 0; i < mantEnd; i++) {
      if (toks[i].isPlaceholder) {
        firstPh = i;
        break;
      }
    }
    final dotIdx = toks.indexWhere((t) => t.t == _T.dot);
    final decimalAt = dotIdx >= 0 && dotIdx < mantEnd && s.hasNum ? dotIdx : -1;

    // Classify commas: 0 literal, 1 thousands separator, 2 scaling.
    final commaKind = <int, int>{};
    var thousands = false;
    var scale = 0;
    var pct = 0;
    for (var i = 0; i < toks.length; i++) {
      final t = toks[i];
      if (t.t == _T.percent) pct++;
      if (t.t != _T.comma) continue;
      if (i >= mantEnd || firstPh < 0 || i < firstPh) {
        commaKind[i] = 0;
        continue;
      }
      var p = i - 1;
      while (p >= 0 && toks[p].t == _T.comma) {
        p--;
      }
      var q = i + 1;
      while (q < mantEnd && toks[q].t == _T.comma) {
        q++;
      }
      final prevPh = p >= 0 && toks[p].isPlaceholder;
      final nextPh = q < mantEnd && toks[q].isPlaceholder;
      if (!prevPh) {
        commaKind[i] = 0;
      } else if (nextPh) {
        commaKind[i] = 1;
        thousands = true;
      } else {
        commaKind[i] = 2;
        scale++;
      }
    }

    final intTypes = <_T>[];
    final fracTypes = <_T>[];
    for (var i = 0; i < mantEnd; i++) {
      if (!toks[i].isPlaceholder) continue;
      if (decimalAt >= 0 && i > decimalAt) {
        fracTypes.add(toks[i].t);
      } else {
        intTypes.add(toks[i].t);
      }
    }
    final nf = fracTypes.length;

    var dec = _decimalOf(absV);
    if (!dec.isZero) {
      dec = _Dec(dec.d, dec.point + 2 * pct - 3 * scale);
    }

    var expo = 0;
    String ip;
    String fp;
    if (expIdx >= 0) {
      final ni = intTypes.isEmpty ? 1 : intTypes.length;
      if (!dec.isZero) {
        final e10 = dec.point - 1;
        expo = (e10 / ni).floor() * ni;
      }
      while (true) {
        final r = _roundDec(
          dec.isZero ? dec : _Dec(dec.d, dec.point - expo),
          nf,
        );
        (ip, fp) = _parts(r, nf);
        if (!dec.isZero && ip.length > ni) {
          expo += ni;
          continue;
        }
        break;
      }
    } else {
      (ip, fp) = _parts(_roundDec(dec, nf), nf);
    }

    final intOut = intTypes.isEmpty
        ? const <String>[]
        : _placeInts(ip, intTypes, thousands);
    final fracOut = _placeFrac(fp, fracTypes);

    final sb = StringBuffer();
    if (negSign) sb.write('-');
    var ii = 0;
    var fi = 0;
    var injected = false;
    for (var i = 0; i < toks.length; i++) {
      final t = toks[i];
      if (i == expIdx) {
        var ne = 0;
        var k = i + 1;
        while (k < toks.length && toks[k].isPlaceholder) {
          ne++;
          k++;
        }
        final sign = t.s[1] == '+'
            ? (expo < 0 ? '-' : '+')
            : (expo < 0 ? '-' : '');
        sb
          ..write(t.s[0])
          ..write(sign)
          ..write(expo.abs().toString().padLeft(ne < 1 ? 1 : ne, '0'));
        i = k - 1;
        continue;
      }
      switch (t.t) {
        case _T.zero || _T.hash || _T.qmark:
          if (i < mantEnd) {
            if (decimalAt >= 0 && i > decimalAt) {
              sb.write(fracOut[fi++]);
            } else {
              sb.write(intOut[ii++]);
            }
          }
        case _T.dot:
          if (i == decimalAt) {
            if (intTypes.isEmpty && ip.isNotEmpty && !injected) {
              sb.write(thousands ? _groupDigits(ip) : ip);
              injected = true;
            }
            sb.write('.');
          } else {
            sb.write('.');
          }
        case _T.comma:
          if (commaKind[i] == 0) sb.write(',');
        case _T.percent:
          sb.write('%');
        case _T.general:
          sb.write(_generalNumber(absV));
        case _T.lit:
          sb.write(t.s);
        case _T.slash || _T.fixedDen:
          sb.write(t.s);
        default:
          break;
      }
    }
    return sb.toString();
  }

  static String _groupDigits(String digits) {
    final sb = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) sb.write(',');
      sb.write(digits[i]);
    }
    return sb.toString();
  }

  /// Right-aligns [ip] over the integer placeholders [types]; surplus digits
  /// go to the leftmost placeholder. Returns one string per placeholder.
  static List<String> _placeInts(String ip, List<_T> types, bool thousands) {
    final n = types.length;
    final len = ip.length;
    final total = len > n ? len : n;
    final chars = List<String>.filled(total, '');
    for (var p = 0; p < total; p++) {
      final idx = total - 1 - p;
      if (p < len) {
        chars[idx] = ip[len - 1 - p];
      } else {
        final t = types[n - 1 - p];
        chars[idx] = switch (t) {
          _T.zero => '0',
          _T.qmark => ' ',
          _ => '',
        };
      }
    }
    if (thousands) {
      var seen = false;
      for (var idx = 0; idx < total; idx++) {
        if (chars[idx].isNotEmpty) seen = true;
        final p = total - 1 - idx;
        if (seen && p > 0 && p % 3 == 0) chars[idx] = '${chars[idx]},';
      }
    }
    final out = <String>[];
    for (var k = 0; k < n; k++) {
      final idx = total - n + k;
      out.add(k == 0 ? chars.sublist(0, idx + 1).join() : chars[idx]);
    }
    return out;
  }

  /// Fraction digits: trailing zeros under `#`/`?` placeholders are dropped.
  static List<String> _placeFrac(String fp, List<_T> types) {
    final out = [for (var k = 0; k < types.length; k++) fp[k]];
    var j = types.length - 1;
    while (j >= 0 && types[j] != _T.zero && fp[j] == '0') {
      out[j] = types[j] == _T.qmark ? ' ' : '';
      j--;
    }
    return out;
  }

  static String _renderFraction(
    _Section s,
    double absV, {
    required bool negSign,
  }) {
    final toks = s.toks;
    final si = toks.indexWhere((t) => t.t == _T.slash);
    var numStart = si;
    while (numStart > 0 && toks[numStart - 1].isPlaceholder) {
      numStart--;
    }
    var denEnd = si + 1;
    int? fixed;
    if (denEnd < toks.length && toks[denEnd].t == _T.fixedDen) {
      fixed = int.tryParse(toks[denEnd].s);
      denEnd++;
    } else {
      while (denEnd < toks.length && toks[denEnd].isPlaceholder) {
        denEnd++;
      }
    }
    final numTypes = [for (var i = numStart; i < si; i++) toks[i].t];
    final denTypes = fixed != null
        ? const <_T>[]
        : [for (var i = si + 1; i < denEnd; i++) toks[i].t];
    final intTypes = [
      for (var i = 0; i < numStart; i++)
        if (toks[i].isPlaceholder) toks[i].t,
    ];
    final hasInt = intTypes.isNotEmpty;

    var maxDen = 1;
    for (var i = 0; i < denTypes.length; i++) {
      maxDen *= 10;
    }
    maxDen -= 1;
    if (maxDen < 1) maxDen = 1;

    var whole = hasInt ? absV.floor() : 0;
    final f = absV - whole;
    var num = 0;
    var den = 1;
    if (fixed != null && fixed > 0) {
      den = fixed;
      num = (f * den).round();
    } else {
      var bestErr = double.infinity;
      for (var d = 1; d <= maxDen; d++) {
        final nn = (f * d).round();
        final err = (f - nn / d).abs();
        if (err < bestErr - 1e-12) {
          bestErr = err;
          num = nn;
          den = d;
        }
      }
    }
    if (hasInt && num >= den) {
      whole += num ~/ den;
      num = num % den;
    }

    final denWidth = fixed != null ? fixed.toString().length : denTypes.length;
    final wholeStr = whole == 0 && !(num == 0) ? '' : whole.toString();
    final intOut = hasInt
        ? _placeInts(wholeStr, intTypes, false)
        : const <String>[];

    String numOut;
    String denOut;
    if (hasInt && num == 0) {
      numOut = ' ' * numTypes.length;
      denOut = ' ' * denWidth;
    } else {
      numOut = _placeInts(num.toString(), numTypes, false).join();
      final denStr = den.toString();
      final sbd = StringBuffer(denStr);
      for (var k = denStr.length; k < denWidth; k++) {
        sbd.write(switch (denTypes[k]) {
          _T.zero => '0',
          _T.qmark => ' ',
          _ => '',
        });
      }
      denOut = sbd.toString();
    }
    final blank = hasInt && num == 0;

    final sb = StringBuffer();
    if (negSign) sb.write('-');
    var ii = 0;
    for (var i = 0; i < toks.length; i++) {
      if (i < numStart) {
        final t = toks[i];
        if (t.isPlaceholder) {
          sb.write(intOut[ii++]);
        } else if (t.t == _T.lit) {
          sb.write(t.s);
        }
      } else if (i == numStart) {
        sb
          ..write(numOut)
          ..write(blank ? ' ' : '/')
          ..write(denOut);
        i = denEnd - 1;
      } else if (toks[i].t == _T.lit) {
        sb.write(toks[i].s);
      }
    }
    return sb.toString();
  }

  // -------------------------------------------------------------------------
  // Date / time rendering
  // -------------------------------------------------------------------------

  /// Excel serial day → [DateTime] (local calendar date + time fraction).
  ///
  /// Returns null for serial 60 in the 1900 system (the fictitious
  /// 1900-02-29, which has no [DateTime] equivalent), and for non-finite or
  /// out-of-range values.
  static DateTime? excelSerialToDateTime(
    double serial, {
    required bool date1904,
  }) {
    if (serial.isNaN || serial.isInfinite) return null;
    final whole = serial.floor();
    if (!date1904 && whole == 60) return null;
    final parts = _dateParts(whole, date1904);
    if (parts == null) return null;
    final seconds = ((serial - whole) * 86400).round();
    return DateTime(
      parts.year,
      parts.month,
      parts.day,
      seconds ~/ 3600,
      (seconds % 3600) ~/ 60,
      seconds % 60,
    );
  }

  /// Calendar parts for a whole-day serial, following Excel's rules
  /// (including the phantom 1900-02-29 and the 1/0/1900 "day zero").
  static ({int year, int month, int day, int weekday})? _dateParts(
    int whole,
    bool date1904,
  ) {
    if (date1904) {
      if (whole < 0 || whole > _maxSerial1900 - _serialOffset1904) return null;
      final dt = DateTime.utc(1904, 1, 1).add(Duration(days: whole));
      return (
        year: dt.year,
        month: dt.month,
        day: dt.day,
        weekday: (whole + _serialOffset1904 - 1) % 7,
      );
    }
    if (whole < 0 || whole > _maxSerial1900) return null;
    if (whole == 0) return (year: 1900, month: 1, day: 0, weekday: 6);
    if (whole == 60) return (year: 1900, month: 2, day: 29, weekday: 3);
    final base = whole < 60
        ? DateTime.utc(1899, 12, 31)
        : DateTime.utc(1899, 12, 30);
    final dt = base.add(Duration(days: whole));
    return (
      year: dt.year,
      month: dt.month,
      day: dt.day,
      weekday: (whole - 1) % 7,
    );
  }

  static String _pad2(int v) => v.toString().padLeft(2, '0');

  static String _renderDate(_Section s, double v, bool date1904) {
    if (v.isNaN || v.isInfinite || v < 0) return _hashes;
    final fd = s.fracDigits;
    var p10 = 1;
    for (var i = 0; i < fd; i++) {
      p10 *= 10;
    }
    final ups = 86400 * p10;
    var whole = v.floor();
    var units = ((v - whole) * ups).round();
    if (units >= ups) {
      if (s.hasTime) {
        units -= ups;
        whole += 1;
      } else {
        units = 0;
      }
    }
    final parts = _dateParts(whole, date1904);
    if (parts == null) return _hashes;

    final secsOfDay = units ~/ p10;
    final fracPart = units % p10;
    final hourDay = secsOfDay ~/ 3600;
    final minute = (secsOfDay % 3600) ~/ 60;
    final second = secsOfDay % 60;
    final totalSecs = whole * 86400 + secsOfDay;

    final sb = StringBuffer();
    for (final t in s.toks) {
      switch (t.t) {
        case _T.year:
          sb.write(
            t.n <= 2
                ? _pad2(parts.year % 100)
                : parts.year.toString().padLeft(4, '0'),
          );
        case _T.month || _T.monthOrMinute:
          final name = _monthNames[parts.month - 1];
          sb.write(switch (t.n) {
            1 => parts.month.toString(),
            2 => _pad2(parts.month),
            3 => name.substring(0, 3),
            5 => name.substring(0, 1),
            _ => name,
          });
        case _T.day:
          final name = _dayNames[parts.weekday];
          sb.write(switch (t.n) {
            1 => parts.day.toString(),
            2 => _pad2(parts.day),
            3 => name.substring(0, 3),
            _ => name,
          });
        case _T.hour:
          var h = hourDay;
          if (s.hasAmPm) {
            h %= 12;
            if (h == 0) h = 12;
          }
          sb.write(t.n == 1 ? h.toString() : _pad2(h));
        case _T.minute:
          sb.write(t.n == 1 ? minute.toString() : _pad2(minute));
        case _T.sec:
          sb.write(t.n == 1 ? second.toString() : _pad2(second));
        case _T.frac:
          sb
            ..write('.')
            ..write(fracPart.toString().padLeft(fd, '0'));
        case _T.ampm:
          final pm = hourDay >= 12;
          final lower = t.s[0] == 'a';
          final full = t.s.length == 5;
          var out = full ? (pm ? 'PM' : 'AM') : (pm ? 'P' : 'A');
          if (lower) out = out.toLowerCase();
          sb.write(out);
        case _T.elapsed:
          final total = switch (t.s) {
            'h' => totalSecs ~/ 3600,
            'm' => totalSecs ~/ 60,
            _ => totalSecs,
          };
          sb.write(total.toString().padLeft(t.n, '0'));
        case _T.lit:
          sb.write(t.s);
        case _T.dot || _T.comma || _T.percent || _T.slash:
          sb.write(t.s);
        default:
          break;
      }
    }
    return sb.toString();
  }
}
