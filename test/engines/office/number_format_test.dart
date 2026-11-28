import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:office_viewer/src/engines/office/ooxml/xlsx/number_format.dart';

String fmt(Object? value, String code, {bool date1904 = false}) =>
    NumberFormat.format(
      value: value,
      formatCode: code,
      date1904: date1904,
    ).text;

void _table(
  String name,
  List<(Object?, String, String)> rows, {
  bool date1904 = false,
}) {
  group(name, () {
    for (final (value, code, expected) in rows) {
      test('$code <- $value', () {
        expect(fmt(value, code, date1904: date1904), expected);
      });
    }
  });
}

void main() {
  test('General and numeric formats', () {
    expect(fmt(42, 'General'), '42');
    expect(fmt(0.5, '0%'), '50%');
    expect(fmt(1234.5, '0.00'), '1234.50');
  });

  test('Excel 1900 date serial produces the right date string', () {
    expect(fmt(1, 'yyyy-mm-dd'), '1900-01-01');
  });

  test('text format passthrough', () {
    expect(fmt('hello', '@'), 'hello');
  });

  _table('numeric placeholders', [
    (1234.5, '0.00', '1234.50'),
    (0, '0.00', '0.00'),
    (5, '0.00', '5.00'),
    (-5, '0.00', '-5.00'),
    (0.005, '0.00', '0.01'),
    (1.005, '0.00', '1.01'),
    (2.675, '0.00', '2.68'),
    (2.5, '0', '3'),
    (0.5, '0', '1'),
    (-2.5, '0', '-3'),
    (-0.5, '0', '-1'),
    (0.4, '0', '0'),
    (-0.001, '0.00', '-0.00'),
    (0, '#', ''),
    (5, '000', '005'),
    (1234.5, '0.0#', '1234.5'),
    (1.25, '0.0#', '1.25'),
    (1, '0.0#', '1.0'),
    (1.256, '0.0#', '1.26'),
    (0.5, '#.##', '.5'),
    (2, '#.##', '2.'),
    (0.5, '0.##', '0.5'),
    (1.5, '0.0?', '1.5 '),
    (1.25, '0.0?', '1.25'),
    (1.5, '0.??', '1.5 '),
    (12, '00.00', '12.00'),
    (123456, '0.0', '123456.0'),
    (1e15, '0', '1000000000000000'),
  ]);

  _table('thousands separator and scaling', [
    (1234567.891, '#,##0', '1,234,568'),
    (1234567.891, '#,##0.00', '1,234,567.89'),
    (1234.5, '#,##0.00', '1,234.50'),
    (12, '#,##0', '12'),
    (0, '#,##0', '0'),
    (999.999, '#,##0.00', '1,000.00'),
    (999999.999, '#,##0.00', '1,000,000.00'),
    (-1234.5, '#,##0.00', '-1,234.50'),
    (12, '0,000', '0,012'),
    (12345, '#,##0,', '12'),
    (1234567, '#,##0,', '1,235'),
    (1234567, '0.0,,"M"', '1.2M'),
    (12345, '0.0,', '12.3'),
    (1500, '0,"K"', '2K'),
    (0.5, '#,##0', '1'),
  ]);

  _table('percent', [
    (0.5, '0%', '50%'),
    (0.12345, '0.00%', '12.35%'),
    (0.005, '0%', '1%'),
    (1, '0%', '100%'),
    (-0.25, '0%', '-25%'),
    (0.0714, '0.0%', '7.1%'),
    (5, r'0\%', '5%'),
    (5, '0"%"', '5%'),
  ]);

  _table('sections', [
    (-5, '0.00;(0.00)', '(5.00)'),
    (5, '0.00;(0.00)', '5.00'),
    (0, '0.00;(0.00)', '0.00'),
    (-5, '0.00;[Red]-0.00', '-5.00'),
    (-5, '0;-0;"zero"', '-5'),
    (0, '0;-0;"zero"', 'zero'),
    (0, '0;-0;;@', ''),
    (-1234, r'#,##0_);(#,##0)', '(1,234)'),
    (1234, r'#,##0_);(#,##0)', '1,234 '),
    (-0.001, '0.00;(0.00)', '(0.00)'),
    (150, '[>100]0.0;0.00', '150.0'),
    (50, '[>100]0.0;0.00', '50.00'),
    (5551234, '[<=9999999]###-####;(###) ###-####', '555-1234'),
    (5551234567, '[<=9999999]###-####;(###) ###-####', '(555) 123-4567'),
    (2500000, '[>=1000000]0.0,,"M";[>=1000]0.0,"K";0', '2.5M'),
    (2500, '[>=1000000]0.0,,"M";[>=1000]0.0,"K";0', '2.5K'),
    (25, '[>=1000000]0.0,,"M";[>=1000]0.0,"K";0', '25'),
    (-25, '[>=1000000]0.0,,"M";[>=1000]0.0,"K";0', '-25'),
    // The fourth section never applies to numbers.
    (7, '0.0;-0.0;0;@', '7.0'),
  ]);

  _table('literals, escapes, currency', [
    (1234.5, r'"$"#,##0.00', r'$1,234.50'),
    (-1234.5, r'"$"#,##0.00', r'-$1,234.50'),
    (12.5, '0.0 "EUR"', '12.5 EUR'),
    (12.5, '0.0"E"', '12.5E'),
    (12.5, '"Total E+2: "0.0', 'Total E+2: 12.5'),
    (12.5, r'0.0\E', '12.5E'),
    (12.5, r'0.0\ \k\g', '12.5 kg'),
    (1234.5, r'[$€-407] #,##0.00', '€ 1,234.50'),
    (1234.5, r'#,##0.00 [$€-407]', '1,234.50 €'),
    (1234.5, r'[$$-409]#,##0.00', r'$1,234.50'),
    (1234.5, r'[$-409]#,##0.00', '1,234.50'),
    (1234.5, r'[$USD] 0.0', 'USD 1234.5'),
    (5, '[Red]0.00', '5.00'),
    (5, '0_)', '5 '),
    (5, '0*-', '5'),
    (5, r'0\_', '5_'),
    (123456789, '000-00-0000', '123-45-6789'),
    (5551234567, '(###) ###-####', '(555) 123-4567'),
    (5, '"Zero"', 'Zero'),
    (5, ';;;', ''),
    (5, '0 "days"', '5 days'),
  ]);

  _table('scientific', [
    (12345, '0.00E+00', '1.23E+04'),
    (0.000123, '0.00E+00', '1.23E-04'),
    (0, '0.00E+00', '0.00E+00'),
    (12345, '0.0E+0', '1.2E+4'),
    (12345, '0.0E-0', '1.2E4'),
    (0.00012, '0.0E-0', '1.2E-4'),
    (12345, '##0.0E+0', '12.3E+3'),
    (-12345, '0.00E+00', '-1.23E+04'),
    (9.999, '0.00E+00', '1.00E+01'),
    (1e100, '0.0E+000', '1.0E+100'),
    (12345, '0.00e+00', '1.23e+04'),
  ]);

  _table('fractions', [
    (1.5, '# ?/?', '1 1/2'),
    (3.25, '# ?/?', '3 1/4'),
    (0.75, '?/?', '3/4'),
    (1.5, '?/?', '3/2'),
    (0.5, '# ?/8', ' 4/8'),
    (0.3333333, '# ??/??', '  1/3 '),
  ]);

  test('fraction with integer value pads the empty fraction', () {
    expect(fmt(2, '# ?/?').trimRight(), '2');
    expect(fmt(2, '# ?/?').length, greaterThan(1));
  });

  group('text section', () {
    test('literal text around @', () {
      expect(fmt('hello', r'"Name: "@'), 'Name: hello');
      expect(fmt('hello', '0.00;-0.00;0;@'), 'hello');
      expect(fmt('hello', '0.00;-0.00;0;"<"@">"'), '<hello>');
      expect(fmt('hello', '0.00;-0.00;0;'), '');
      expect(fmt('hello', '0.00'), 'hello');
    });

    test('quoted @ is a literal, not a text placeholder', () {
      expect(fmt(5, '0.0 "@"'), '5.0 @');
    });

    test('forceText keeps shared strings untouched by numeric formats', () {
      final r = NumberFormat.format(
        value: '12',
        formatCode: '0.00',
        date1904: false,
        forceText: true,
      );
      expect(r.text, '12');
      final t = NumberFormat.format(
        value: 'x',
        formatCode: '"Item "@',
        date1904: false,
        forceText: true,
      );
      expect(t.text, 'Item x');
    });

    test('numbers in a text format display as General', () {
      expect(fmt(42, '@'), '42');
      expect(fmt(1234.5, '@'), '1234.5');
    });
  });

  test('numeric strings parse before formatting', () {
    expect(fmt('12.5', '0.00'), '12.50');
  });

  test('colour hint follows the chosen section', () {
    final neg = NumberFormat.format(
      value: -3,
      formatCode: '0.00;[Red]-0.00',
      date1904: false,
    );
    expect(neg.colorHint, const Color(0xFFFF0000));
    final pos = NumberFormat.format(
      value: 3,
      formatCode: '0.00;[Red]-0.00',
      date1904: false,
    );
    expect(pos.colorHint, isNull);
  });

  _table('dates (1900 system)', [
    (41640, 'm/d/yy', '1/1/14'),
    (41640, 'mm/dd/yyyy', '01/01/2014'),
    (1, 'mm/dd/yyyy', '01/01/1900'),
    (31, 'mm/dd/yyyy', '01/31/1900'),
    (32, 'mm/dd/yyyy', '02/01/1900'),
    (59, 'mm/dd/yyyy', '02/28/1900'),
    (60, 'mm/dd/yyyy', '02/29/1900'),
    (61, 'mm/dd/yyyy', '03/01/1900'),
    (62, 'mm/dd/yyyy', '03/02/1900'),
    (366, 'mm/dd/yyyy', '12/31/1900'),
    (367, 'mm/dd/yyyy', '01/01/1901'),
    (25569, 'mm/dd/yyyy', '01/01/1970'),
    (36526, 'mm/dd/yyyy', '01/01/2000'),
    (36585, 'mm/dd/yyyy', '02/29/2000'),
    (43831, 'mm/dd/yyyy', '01/01/2020'),
    (44197, 'mm/dd/yyyy', '01/01/2021'),
    (2958465, 'mm/dd/yyyy', '12/31/9999'),
    (0, 'm/d/yyyy', '1/0/1900'),
    (43831, 'd-mmm-yy', '1-Jan-20'),
    (43831, 'd-mmm', '1-Jan'),
    (43831, 'mmm-yy', 'Jan-20'),
    (43831, 'mmmm d, yyyy', 'January 1, 2020'),
    (43831, 'mmmmm', 'J'),
    (43831, 'dddd', 'Wednesday'),
    (43831, 'ddd, mmm d', 'Wed, Jan 1'),
    (43831, 'yy', '20'),
    (43831, 'yyyy', '2020'),
    (43831, 'd', '1'),
    (43831, 'dd', '01'),
    (43831, r'[$-409]d-mmm-yy', '1-Jan-20'),
    (43831, 'yyyy"年"m"月"', '2020年1月'),
    (1, 'dddd', 'Sunday'),
    (59, 'dddd', 'Tuesday'),
    (60, 'dddd', 'Wednesday'),
    (61, 'dddd', 'Thursday'),
    (43831.5, 'm/d/yy h:mm', '1/1/20 12:00'),
    (43831.75, 'yyyy-mm-dd hh:mm:ss', '2020-01-01 18:00:00'),
    (43831.75, 'mm/dd/yy hh:mm', '01/01/20 18:00'),
    (43831.999999999, 'yyyy-mm-dd hh:mm:ss', '2020-01-02 00:00:00'),
    (43831, 'yyyy-mm-dd', '2020-01-01'),
    (43831.9999999, 'yyyy-mm-dd', '2020-01-01'),
  ]);

  _table('dates (1904 system)', [
    (0, 'mm/dd/yyyy', '01/01/1904'),
    (1, 'mm/dd/yyyy', '01/02/1904'),
    (59, 'mm/dd/yyyy', '02/29/1904'),
    (60, 'mm/dd/yyyy', '03/01/1904'),
    (365, 'mm/dd/yyyy', '12/31/1904'),
    (366, 'mm/dd/yyyy', '01/01/1905'),
    (42369, 'mm/dd/yyyy', '01/01/2020'),
    (42369.5, 'm/d/yy h:mm', '1/1/20 12:00'),
    (0, 'dddd', 'Friday'),
    (42369, 'dddd', 'Wednesday'),
  ], date1904: true);

  test('1900 and 1904 systems differ by 1462 days', () {
    for (final serial in [1500, 25569, 43831, 45000]) {
      expect(
        fmt(serial, 'yyyy-mm-dd'),
        fmt(serial - 1462, 'yyyy-mm-dd', date1904: true),
      );
    }
  });

  test('excelSerialToDateTime', () {
    DateTime d(double s, {bool is1904 = false}) =>
        NumberFormat.excelSerialToDateTime(s, date1904: is1904)!;
    expect(d(1), DateTime(1900, 1, 1));
    expect(d(59), DateTime(1900, 2, 28));
    expect(NumberFormat.excelSerialToDateTime(60, date1904: false), isNull);
    expect(d(61), DateTime(1900, 3, 1));
    expect(d(43831), DateTime(2020, 1, 1));
    expect(d(43831.75), DateTime(2020, 1, 1, 18));
    expect(d(0, is1904: true), DateTime(1904, 1, 1));
    expect(d(42369.5, is1904: true), DateTime(2020, 1, 1, 12));
    expect(
      NumberFormat.excelSerialToDateTime(double.nan, date1904: false),
      isNull,
    );
  });

  _table('times', [
    (0.5, 'h:mm AM/PM', '12:00 PM'),
    (0.75, 'h:mm AM/PM', '6:00 PM'),
    (0, 'h:mm AM/PM', '12:00 AM'),
    (0.25, 'h:mm:ss AM/PM', '6:00:00 AM'),
    (0.75, 'h:mm A/P', '6:00 P'),
    (0.75, 'h:mm am/pm', '6:00 pm'),
    (0.5, 'h:mm:ss', '12:00:00'),
    (0.75, 'hh:mm', '18:00'),
    (0.25, 'h:mm', '6:00'),
    (0.25, 'hh:mm', '06:00'),
    (86399 / 86400, 'hh:mm:ss', '23:59:59'),
    (0.99999999, 'hh:mm:ss', '00:00:00'),
    (0.0208333333333333, 'h:mm', '0:30'),
    // m/mm are minutes after h or before s, otherwise months.
    (0.0208333333333333, 'mm:ss', '30:00'),
    (0.0001, 'mm:ss.0', '00:08.6'),
    (0.00001, 'ss.00', '00.86'),
    (0.00001, 'ss.000', '00.864'),
    (0.5208333333333333, r'h "h" m "m"', '12 h 30 m'),
    (0.5208333333333333, 'h:m', '12:30'),
    (0.5208333333333333, 'hh"h"mm"m"', '12h30m'),
    (43831.5208333333333, 'm/d/yy h:mm', '1/1/20 12:30'),
    (43831.5208333333333, 'mmm d, h:mm', 'Jan 1, 12:30'),
    (1.5, '[h]:mm:ss', '36:00:00'),
    (2.0208333333333333, '[h]:mm', '48:30'),
    (1.5, '[m]:ss', '2160:00'),
    (0.001, '[s]', '86'),
    (1.5, '[hh]:mm', '36:00'),
    (0.5, '[h]', '12'),
  ]);

  test('negative and out-of-range date serials show hashes', () {
    expect(fmt(-1, 'yyyy-mm-dd'), startsWith('#'));
    expect(fmt(3000000, 'yyyy-mm-dd'), startsWith('#'));
  });

  _table('General edge cases', [
    (0, 'General', '0'),
    (-0.0, 'General', '0'),
    (42, 'General', '42'),
    (42.0, 'General', '42'),
    (-42, 'General', '-42'),
    (100, 'General', '100'),
    (0.5, 'General', '0.5'),
    (1234.5, 'General', '1234.5'),
    (-1234.5, 'General', '-1234.5'),
    (0.1 + 0.2, 'General', '0.3'),
    (1 / 3, 'General', '0.333333333'),
    (2 / 3, 'General', '0.666666667'),
    (3.14159265358979, 'General', '3.141592654'),
    (123456789.123, 'General', '123456789.1'),
    (1234567890.5, 'General', '1234567891'),
    (10000000000, 'General', '10000000000'),
    (12345678901, 'General', '12345678901'),
    (99999999999, 'General', '99999999999'),
    (99999999999.6, 'General', '1E+11'),
    (123456789012, 'General', '1.23457E+11'),
    (100000000000, 'General', '1E+11'),
    (150000000000, 'General', '1.5E+11'),
    (-1234567890123, 'General', '-1.23457E+12'),
    (1e15, 'General', '1E+15'),
    (1e100, 'General', '1E+100'),
    (1.234567e100, 'General', '1.2346E+100'),
    (0.0001, 'General', '0.0001'),
    (0.000123456789, 'General', '0.000123457'),
    (0.00001, 'General', '1E-05'),
    (0.00001234, 'General', '1.234E-05'),
    (1.23456789e-7, 'General', '1.23457E-07'),
    (-0.00001, 'General', '-1E-05'),
    (1e-100, 'General', '1E-100'),
    (5, 'general', '5'),
    (5, '', '5'),
    ('abc', 'General', 'abc'),
    (null, 'General', ''),
    (double.nan, 'General', '#NUM!'),
  ]);

  test('negative zero renders without a sign in numeric formats', () {
    expect(fmt(-0.0, '0.00'), '0.00');
    expect(fmt(-0.0, '0.00;(0.00)'), '0.00');
  });

  test('built-in format codes resolve', () {
    expect(NumberFormat.resolveCode(2, const {}), '0.00');
    expect(NumberFormat.resolveCode(14, const {}), 'm/d/yy');
    expect(NumberFormat.resolveCode(164, const {164: '0.0'}), '0.0');
    expect(NumberFormat.resolveCode(999, const {}), 'General');
    expect(fmt(1234.5, NumberFormat.resolveCode(4, const {})), '1,234.50');
    expect(fmt(0.256, NumberFormat.resolveCode(10, const {})), '25.60%');
    expect(fmt(12345, NumberFormat.resolveCode(11, const {})), '1.23E+04');
    expect(fmt(43831, NumberFormat.resolveCode(15, const {})), '1-Jan-20');
    expect(
      fmt(43831.5, NumberFormat.resolveCode(22, const {})),
      '1/1/20 12:00',
    );
    expect(fmt(1.5, NumberFormat.resolveCode(12, const {})), '1 1/2');
  });
}
