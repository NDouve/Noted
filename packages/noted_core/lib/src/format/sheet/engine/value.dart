// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dates.dart';
import 'decimal.dart';

/// What a cell of a sheet holds: a [CellValue] or a [FormulaContent].
sealed class CellContent {
  const CellContent();
}

/// A formula cell's source, `=` first.
final class FormulaContent extends CellContent {
  const FormulaContent(this.source);

  final String source;

  @override
  bool operator ==(Object other) => other is FormulaContent && other.source == source;

  @override
  int get hashCode => source.hashCode;

  @override
  String toString() => source;
}

/// A typed value: what a plain cell holds and what a formula gives.
sealed class CellValue extends CellContent {
  const CellValue();

  /// [value] as a number, or `#NUM!` if it isn't finite.
  static CellValue number(double value) => value.isFinite ? NumberValue(value) : const ErrorValue(FormulaError.number);

  /// The value as invariant text, as `&` joins it: the shortest decimal,
  /// `TRUE` or `FALSE`, an ISO date, nothing for a blank, an error's code.
  String get text;

  @override
  String toString() => '$runtimeType($text)';
}

/// A finite number. Negative zero becomes zero.
final class NumberValue extends CellValue {
  const NumberValue(double value) : value = value + 0.0;

  final double value;

  @override
  String get text => shortestDecimal(value);

  @override
  bool operator ==(Object other) => other is NumberValue && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

final class TextValue extends CellValue {
  const TextValue(this.value);

  final String value;

  @override
  String get text => value;

  @override
  bool operator ==(Object other) => other is TextValue && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

final class BooleanValue extends CellValue {
  const BooleanValue(this.value);

  final bool value;

  @override
  String get text => value ? 'TRUE' : 'FALSE';

  @override
  bool operator ==(Object other) => other is BooleanValue && other.value == value;

  @override
  int get hashCode => value.hashCode;
}

/// A civil date from 1900-01-01 to 9999-12-31, with or without a time to the
/// second. It has no time zone.
final class DateValue extends CellValue {
  const DateValue._(this.day, this.second);

  /// The date, or null if it doesn't exist or is out of range.
  static DateValue? of(int year, int month, int day, [int? second]) {
    if (year < 1900 || year > 9999 || month < 1 || month > 12) return null;
    if (day < 1 || day > daysInMonth(year, month)) return null;
    return ofDay(dayNumber(year, month, day), second);
  }

  /// The date of a [dayNumber], or null if it is out of range.
  static DateValue? ofDay(int day, [int? second]) {
    if (day < 1 || day > lastDay) return null;
    if (second != null && (second < 0 || second >= 86400)) return null;
    return DateValue._(day, second);
  }

  /// The date of an Excel 1900 serial number, or null if there is none: under
  /// 1, past 9999, or 60 (the 29 February 1900 that never was).
  static DateValue? fromSerial(double serial) {
    if (!(serial >= 1 && serial < lastDay + 2)) return null;
    final whole = serial.floor();
    if (whole == 60) return null;
    final day = whole < 60 ? whole : whole - 1;
    final second = ((serial - whole) * 86400).round();
    if (second == 86400) return ofDay(day + 1, 0);
    return ofDay(day, second == 0 ? null : second);
  }

  /// `2024-02-29` or `2024-02-29T12:00:00` (a space for the `T` also reads);
  /// null for any other text.
  static DateValue? tryParse(String text) {
    if (text.length > 19) return null;
    final match = _iso.firstMatch(text);
    if (match == null) return null;
    int part(int group) => int.parse(match[group]!);
    int? second;
    if (match[4] != null) {
      if (part(4) > 23 || part(5) > 59 || part(6) > 59) return null;
      second = part(4) * 3600 + part(5) * 60 + part(6);
    }
    return of(part(1), part(2), part(3), second);
  }

  static final RegExp _iso = RegExp(r'^(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d):(\d\d))?$');

  /// Days since 1899-12-31, counted on the real calendar.
  final int day;

  /// Seconds since midnight; null for a date without a time.
  final int? second;

  int get year => civilOf(day).year;
  int get month => civilOf(day).month;
  int get dayOfMonth => civilOf(day).day;

  /// The Excel 1900 serial number.
  double get serial => (day < 60 ? day : day + 1) + (second ?? 0) / 86400;

  /// `2024-02-29`.
  String get dateText {
    final civil = civilOf(day);
    return '${civil.year}-${_two(civil.month)}-${_two(civil.day)}';
  }

  /// `12:00:00`; midnight for a date without a time.
  String get timeText {
    final s = second ?? 0;
    return '${_two(s ~/ 3600)}:${_two(s ~/ 60 % 60)}:${_two(s % 60)}';
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  String get text => second == null ? dateText : '${dateText}T$timeText';

  @override
  bool operator ==(Object other) => other is DateValue && other.day == day && other.second == second;

  @override
  int get hashCode => Object.hash(day, second);
}

final class BlankValue extends CellValue {
  const BlankValue();

  @override
  String get text => '';

  @override
  bool operator ==(Object other) => other is BlankValue;

  @override
  int get hashCode => 0;
}

final class ErrorValue extends CellValue {
  const ErrorValue(this.error);

  final FormulaError error;

  @override
  String get text => error.code;

  @override
  bool operator ==(Object other) => other is ErrorValue && other.error == error;

  @override
  int get hashCode => error.hashCode;
}

enum FormulaError {
  divisionByZero('#DIV/0!'),
  notAvailable('#N/A'),
  value('#VALUE!'),
  reference('#REF!'),
  name('#NAME?'),
  number('#NUM!'),
  cycle('#CYCLE!'),
  parse('#ERROR!');

  const FormulaError(this.code);

  /// What the cell shows.
  final String code;

  static FormulaError? tryParse(String code) {
    for (final error in values) {
      if (error.code == code) return error;
    }
    return null;
  }
}
