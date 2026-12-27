// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The integers a [double] holds exactly end here (2^53 - 1).
const double maxExactInteger = 9007199254740991;

/// A civil date, without a time or a zone: years 1 to 9999.
final class DataDate implements Comparable<DataDate> {
  /// The date [day] days after 1970-01-01.
  const DataDate(this.day);

  final int day;

  /// The date with these parts, or null when the calendar doesn't have it.
  static DataDate? of(int year, int month, int day) {
    if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1 || day > _daysIn(year, month)) return null;
    // Years that start in March, so that a leap day comes last.
    final shifted = month > 2 ? year : year - 1;
    final monthsOn = month > 2 ? month - 3 : month + 9;
    final yearDay = (153 * monthsOn + 2) ~/ 5 + day - 1;
    return DataDate(shifted * 365 + shifted ~/ 4 - shifted ~/ 100 + shifted ~/ 400 + yearDay - _epoch);
  }

  /// Reads `2024-02-29`, and nothing else.
  static DataDate? parse(String text) {
    if (text.length != 10 || text.codeUnitAt(4) != _dash || text.codeUnitAt(7) != _dash) return null;
    final year = _digits(text, 0, 4), month = _digits(text, 5, 7), day = _digits(text, 8, 10);
    return year == null || month == null || day == null ? null : of(year, month, day);
  }

  ({int year, int month, int day}) get parts {
    final days = day + _epoch;
    final era = days ~/ 146097, eraDay = days % 146097;
    final eraYear = (eraDay - eraDay ~/ 1460 + eraDay ~/ 36524 - eraDay ~/ 146096) ~/ 365;
    final yearDay = eraDay - (365 * eraYear + eraYear ~/ 4 - eraYear ~/ 100);
    final monthsOn = (5 * yearDay + 2) ~/ 153;
    final month = monthsOn < 10 ? monthsOn + 3 : monthsOn - 9;
    return (
      year: era * 400 + eraYear + (month > 2 ? 0 : 1),
      month: month,
      day: yearDay - (153 * monthsOn + 2) ~/ 5 + 1,
    );
  }

  @override
  int compareTo(DataDate other) => day.compareTo(other.day);

  @override
  bool operator ==(Object other) => other is DataDate && other.day == day;

  @override
  int get hashCode => day.hashCode;

  /// The ISO form: `2024-02-29`.
  @override
  String toString() {
    final (:year, :month, :day) = parts;
    return '${_pad(year, 4)}-${_pad(month, 2)}-${_pad(day, 2)}';
  }
}

/// An instant, to the microsecond, in the years 1 to 9999 of UTC.
final class DataTime implements Comparable<DataTime> {
  const DataTime(this.date, this.microsecond);

  /// The civil day in UTC.
  final DataDate date;

  /// The microseconds since the start of [date].
  final int microsecond;

  /// Reads an ISO date and time that has its offset, such as
  /// `2024-02-29T10:30:00+01:00`. Digits after the sixth decimal are dropped.
  static DataTime? parse(String text) {
    // The offset is found by its place, so a long text costs nothing.
    if (text.length < 17 || text.length > 64 || text[10] != 'T') return null;
    final date = DataDate.parse(text.substring(0, 10));
    final parts = _timePattern.matchAsPrefix(text, 11);
    if (date == null || parts == null) return null;
    final hour = int.parse(parts[1]!), minute = int.parse(parts[2]!), second = int.parse(parts[3] ?? '0');
    final offsetHour = int.parse(parts[6] ?? '0'), offsetMinute = int.parse(parts[7] ?? '0');
    if (hour > 23 || minute > 59 || second > 59 || offsetHour > 23 || offsetMinute > 59) return null;
    final fraction = (parts[4] ?? '').padRight(6, '0').substring(0, 6);
    final offset = (offsetHour * 60 + offsetMinute) * (parts[5] == '-' ? -1 : 1);
    final minutes = hour * 60 + minute - offset;
    final day = date.day + (minutes / 1440).floor();
    if (day < _firstDay || day > _lastDay) return null;
    return DataTime(DataDate(day), (minutes % 1440 * 60 + second) * 1000000 + int.parse(fraction));
  }

  static final RegExp _timePattern = RegExp(
    r'([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?(?:Z|([+-])([0-9]{2})(?::?([0-9]{2}))?)$',
  );

  @override
  int compareTo(DataTime other) {
    final byDay = date.compareTo(other.date);
    return byDay != 0 ? byDay : microsecond.compareTo(other.microsecond);
  }

  @override
  bool operator ==(Object other) => other is DataTime && other.date == date && other.microsecond == microsecond;

  @override
  int get hashCode => Object.hash(date, microsecond);

  /// The ISO form in UTC: `2024-02-29T09:30:00Z`.
  @override
  String toString() {
    final seconds = microsecond ~/ 1000000, rest = microsecond % 1000000;
    final clock = '${_pad(seconds ~/ 3600, 2)}:${_pad(seconds ~/ 60 % 60, 2)}:${_pad(seconds % 60, 2)}';
    return '${date}T$clock${rest == 0 ? '' : '.${_pad(rest, 6)}'}Z';
  }
}

/// A cell without a usable value: an error in its source, or a value that
/// doesn't fit its field.
final class DataFault {
  const DataFault([this.code = '']);

  /// What the source calls the error, such as `#DIV/0!`.
  final String code;

  @override
  bool operator ==(Object other) => other is DataFault && other.code == code;

  @override
  int get hashCode => code.hashCode;

  @override
  String toString() => 'DataFault($code)';
}

/// Orders text by Unicode code points. [String.compareTo] orders by UTF-16
/// code units, which puts U+1F600 before U+FF5E.
int compareText(String a, String b) {
  final shorter = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < shorter; i++) {
    final x = a.codeUnitAt(i), y = b.codeUnitAt(i);
    if (x != y) return _codePointRank(x).compareTo(_codePointRank(y));
  }
  return a.length.compareTo(b.length);
}

/// Moves the surrogates, which stand for U+10000 and up, behind U+FFFF.
int _codePointRank(int unit) => unit < 0xD800 ? unit : (unit < 0xE000 ? unit + 0x2000 : unit - 0x800);

/// Orders two values of one field. Null comes last, also when [descending].
int compareValues(Object? a, Object? b, {bool descending = false}) {
  if (a == null || b == null) return a == b ? 0 : (a == null ? 1 : -1);
  final order = switch (a) {
    final String text => compareText(text, b as String),
    final bool flag => (flag ? 1 : 0) - (b as bool ? 1 : 0),
    _ => (a as Comparable<Object?>).compareTo(b),
  };
  return descending ? -order : order;
}

/// The text of a value, the same on every device. Null has none.
String valueText(Object? value) {
  if (value == null) return '';
  if (value is! double) return '$value';
  // The web writes 12.0 as 12.
  final text = '${unsignedZero(value)}';
  return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
}

/// [value], with -0 as 0.
double unsignedZero(double value) => value == 0 ? 0 : value;

const int _dash = 0x2D;

/// The days from 0000-03-01 to 1970-01-01.
const int _epoch = 719468;

/// 0001-01-01 and 9999-12-31.
const int _firstDay = -719162;
const int _lastDay = 2932896;

int _daysIn(int year, int month) => switch (month) {
  2 => year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28,
  4 || 6 || 9 || 11 => 30,
  _ => 31,
};

int? _digits(String text, int start, int end) {
  var value = 0;
  for (var i = start; i < end; i++) {
    final digit = text.codeUnitAt(i) - 0x30;
    if (digit < 0 || digit > 9) return null;
    value = value * 10 + digit;
  }
  return value;
}

String _pad(int value, int width) => '$value'.padLeft(width, '0');
