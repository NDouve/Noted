// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart';

/// An Excel number format as a Sheet box has it.
final class ExcelNumberFormat {
  const ExcelNumberFormat(this.format, {this.isDate = false, this.isShown = true, this.sameLayout = true});

  /// Null for the general format.
  final SheetNumberFormat? format;

  /// Whether a number in it is a day (with or without a time). A format of
  /// times alone isn't: its number stays one.
  final bool isDate;

  /// Whether the box shows it. If not, [format] keeps its code.
  final bool isShown;

  /// Whether a date is laid out as Noted does it.
  final bool sameLayout;
}

/// The codes Excel doesn't write in a file, by their id. The East Asian ones
/// differ by country; a date and a time stand for them.
const Map<int, String> _builtIn = {
  1: '0', 2: '0.00', 3: '#,##0', 4: '#,##0.00', //
  5: r'"$"#,##0_);\("$"#,##0\)', 6: r'"$"#,##0_);[Red]\("$"#,##0\)',
  7: r'"$"#,##0.00_);\("$"#,##0.00\)', 8: r'"$"#,##0.00_);[Red]\("$"#,##0.00\)',
  9: '0%', 10: '0.00%', 11: '0.00E+00', 12: '# ?/?', 13: '# ??/??',
  14: 'm/d/yyyy', 15: 'd-mmm-yy', 16: 'd-mmm', 17: 'mmm-yy',
  18: 'h:mm AM/PM', 19: 'h:mm:ss AM/PM', 20: 'h:mm', 21: 'h:mm:ss', 22: 'm/d/yyyy h:mm',
  37: r'#,##0_);\(#,##0\)', 38: r'#,##0_);[Red]\(#,##0\)',
  39: r'#,##0.00_);\(#,##0.00\)', 40: r'#,##0.00_);[Red]\(#,##0.00\)',
  41: r'_(* #,##0_);_(* \(#,##0\);_(* "-"_);_(@_)',
  42: r'_("$"* #,##0_);_("$"* \(#,##0\);_("$"* "-"_);_(@_)',
  43: r'_(* #,##0.00_);_(* \(#,##0.00\);_(* "-"??_);_(@_)',
  44: r'_("$"* #,##0.00_);_("$"* \(#,##0.00\);_("$"* "-"??_);_(@_)',
  45: 'mm:ss', 46: '[h]:mm:ss', 47: 'mm:ss.0', 48: '##0.0E+0', 49: '@',
  27: 'yyyy/m/d', 28: 'yyyy/m/d', 29: 'yyyy/m/d', 30: 'yyyy/m/d', 31: 'yyyy/m/d', 36: 'yyyy/m/d',
  50: 'yyyy/m/d', 51: 'yyyy/m/d', 52: 'yyyy/m/d', 53: 'yyyy/m/d', 54: 'yyyy/m/d', 57: 'yyyy/m/d', 58: 'yyyy/m/d',
  32: 'h:mm', 33: 'h:mm:ss', 34: 'h:mm', 35: 'h:mm:ss', 55: 'h:mm', 56: 'h:mm:ss',
};

/// The format with the id [id], whose code is [code] if the file has one.
ExcelNumberFormat excelNumberFormat(int id, String? code) {
  final known = excelFormatCode(id, code);
  if (known != null) return readExcelFormat(known);
  return ExcelNumberFormat(null, isShown: id == 0);
}

/// The code of the format [id]; null if neither the file ([code]) nor Excel has one.
String? excelFormatCode(int id, String? code) => code ?? _builtIn[id];

/// How far 1904-01-01, day 0 of the other date system, is in the 1900 one.
const int days1904 = 1462;

/// The longest code Excel has.
const int _longest = 255;

/// Reads the format [code]: Noted's own where it shows the same, else the code
/// itself. Of a date only the layout may differ.
ExcelNumberFormat readExcelFormat(String code) {
  final kept = SheetNumberFormat.excel(code);
  if (code.length > _longest) return ExcelNumberFormat(kept, isShown: false);
  final sections = _sections(code);
  final first = sections.first;
  if (sections.length == 1 && (first.isEmpty || first.toLowerCase() == 'general')) return const ExcelNumberFormat(null);
  // Text shows as it is; so does a number in a text format.
  if (code == '@') return ExcelNumberFormat(kept);
  if (isExcelDateFormat(first)) return _date(first, kept);
  final number = _number(sections);
  return number == null ? ExcelNumberFormat(kept, isShown: false) : ExcelNumberFormat(number);
}

/// A code's parts between `;`, the ones in quotes or escaped aside.
List<String> _sections(String code) {
  final sections = <String>[];
  var from = 0;
  for (final match in RegExp(r'"[^"]*"|\\.|\[[^\]]*\]|;').allMatches(code)) {
    if (match[0] != ';') continue;
    sections.add(code.substring(from, match.start));
    from = match.end;
  }
  return sections..add(code.substring(from));
}

final RegExp _dateNoise = RegExp(r'"[^"]*"|\\.|_.|\*.|\[(?!h+\]|m+\]|s+\])[^\]]*\]', caseSensitive: false);

ExcelNumberFormat _date(String section, SheetNumberFormat kept) {
  // A literal still parts the letters beside it.
  final plain = section.replaceAll(_dateNoise, ' ').toLowerCase().replaceAll(RegExp('am/pm|a/p'), ' ');
  final parts = [for (final match in RegExp('[a-z]+').allMatches(plain)) match[0]!];
  var years = 0, months = 0, days = 0, weekdays = 0, hours = 0, minutes = 0, seconds = 0, others = 0;
  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    if (part.split('').toSet().length > 1) {
      others++;
      continue;
    }
    switch (part[0]) {
      case 'y':
        years++;
      case 'd':
        part.length > 2 ? weekdays++ : days++;
      case 'h':
        hours++;
      case 's':
        seconds++;
      // An m beside hours or seconds is minutes.
      case 'm':
        final minute = (i > 0 && parts[i - 1][0] == 'h') || (i + 1 < parts.length && parts[i + 1][0] == 's');
        minute ? minutes++ : months++;
      default:
        others++;
    }
  }
  final isDate = years + months + days + weekdays > 0;
  final day = years == 1 && months == 1 && days == 1 && weekdays == 0;
  final time = hours == 1 && minutes == 1 && seconds <= 1;
  final noTime = hours + minutes + seconds == 0;
  if (others > 0 || plain.contains('[') || RegExp(r's\s*[.,]\s*0').hasMatch(plain) || !day || !(time || noTime)) {
    return ExcelNumberFormat(kept, isDate: isDate, isShown: false);
  }
  final bare = section.replaceAll(RegExp(r'^\[\$-[^\]]*\]|\\|"'), '').toLowerCase();
  return ExcelNumberFormat(
    SheetNumberFormat(time ? SheetFormatKind.datetime : SheetFormatKind.date),
    isDate: true,
    sameLayout: bare == (time ? 'yyyy-mm-dd hh:mm:ss' : 'yyyy-mm-dd'),
  );
}

/// A literal before the digits: quoted, escaped, `[$€-407]` or a bare sign.
final RegExp _literal = RegExp(r'"([^"]*)"|\\(.)|\[\$([^\]-]*)(?:-[^\]]*)?\]|([$€£¥ ])', unicode: true);
final RegExp _digits = RegExp(r'^(#,##)?0(?:\.(?:(0{1,10})|(###)))?(%)?$');

SheetNumberFormat? _number(List<String> sections) {
  // The space of a character is no part of what shows.
  String shown(String section) => section.replaceAll(RegExp(r'_.'), '');
  final first = shown(sections[0]);
  if (sections.length > 4) return null;
  if (sections.length > 1) {
    final negative = shown(sections[1]);
    if (!['-', r'\-', '"-"'].any((sign) => negative == '$sign$first')) return null;
  }
  if (sections.length > 2 && shown(sections[2]) != first) return null;
  if (sections.length > 3 && shown(sections[3]) != '@') return null;

  var at = 0;
  final symbol = StringBuffer();
  for (var match = _literal.matchAsPrefix(first); match != null; match = _literal.matchAsPrefix(first, at)) {
    symbol.write(match[1] ?? match[2] ?? match[3] ?? match[4]);
    at = match.end;
  }
  final digits = _digits.firstMatch(first.substring(at));
  if (digits == null) return null;
  final grouping = digits[1] != null;
  final decimals = digits[2]?.length ?? 0;
  final isPercent = digits[4] != null;
  // `0.###`: as many decimals as there are.
  final open = digits[3] != null;
  if (symbol.isEmpty) {
    if (isPercent) {
      return open ? null : SheetNumberFormat(SheetFormatKind.percent, decimals: decimals, grouping: grouping);
    }
    return SheetNumberFormat(SheetFormatKind.number, decimals: open ? null : decimals, grouping: grouping);
  }
  if (isPercent || open || symbol.length > SheetNumberFormat.maxCurrency) return null;
  return SheetNumberFormat(SheetFormatKind.currency, decimals: decimals, grouping: grouping, currency: '$symbol');
}

/// [days] as the time format [code] shows it, always with 24 hours: `15:30`,
/// and `30:00` where it counts on past a day (`[h]:mm`). Null if [code] isn't a
/// format of times alone, or shows less than a second or a time before 0.
String? excelTimeText(double days, String code) {
  if (code.length > _longest) return null;
  final section = _sections(code).first;
  if (!isExcelDateFormat(section) || !(days >= 0 && days < 1e6)) return null;
  final plain = section.replaceAll(_dateNoise, ' ').toLowerCase().replaceAll(RegExp('am/pm|a/p'), ' ');
  if (plain.contains(RegExp(r'[^hms\s:.,\[\]]')) || RegExp(r's\]?\s*[.,]\s*0').hasMatch(plain)) return null;
  // Months, not minutes.
  if (!plain.contains(RegExp('[hs]')) && !plain.contains('[')) return null;
  String two(int n) => '$n'.padLeft(2, '0');
  final counts = plain.contains('[');
  final total = (days * 86400).round();
  final seconds = counts ? total : total % 86400;
  final hour = seconds ~/ 3600, minute = seconds ~/ 60 % 60, second = seconds % 60;
  if (plain.contains('h')) return '${two(hour)}:${two(minute)}${plain.contains('s') ? ':${two(second)}' : ''}';
  if (plain.contains('[s')) return '$seconds';
  if (plain.contains('[m')) return '${two(seconds ~/ 60)}${plain.contains('s') ? ':${two(second)}' : ''}';
  return '${hour > 0 ? '${two(hour)}:' : ''}${two(minute)}:${two(second)}';
}

/// [number] with the digits a code like `00000` or `000-0000` asks for, as
/// for a postal code. Null for another code, or a number that isn't whole.
String? excelDigitsText(double number, String code) {
  if (code.length > _longest) return null;
  final places = code.replaceAll(RegExp(r'[\\"]'), '');
  final zeros = '0'.allMatches(places).length;
  if (zeros < 2 || !RegExp(r'^[0 \-]+$').hasMatch(places)) return null;
  if (number != number.truncateToDouble() || number < 0 || number >= 1e15) return null;
  final digits = '${number.toInt()}'.padLeft(zeros, '0');
  // More digits than places stand before the first one.
  var at = digits.length - zeros;
  final text = StringBuffer(digits.substring(0, at));
  for (var i = 0; i < places.length; i++) {
    text.write(places[i] == '0' ? digits[at++] : places[i]);
  }
  return '$text';
}
