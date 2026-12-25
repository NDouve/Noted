// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dates.dart';
import 'evaluator.dart';
import 'functions.dart';
import 'value.dart';

const List<SheetFunction> dateFunctions = [
  SheetFunction('TODAY', 0, 0, _today, isVolatile: true),
  SheetFunction('NOW', 0, 0, _now, isVolatile: true),
  SheetFunction('DATE', 3, 3, _date),
  SheetFunction('YEAR', 1, 1, _year),
  SheetFunction('MONTH', 1, 1, _month),
  SheetFunction('DAY', 1, 1, _day),
  SheetFunction('WEEKDAY', 1, 2, _weekday),
  SheetFunction('EDATE', 2, 2, _eDate),
  SheetFunction('EOMONTH', 2, 2, _eoMonth),
  SheetFunction('DATEDIF', 3, 3, _dateDif),
  SheetFunction('NETWORKDAYS', 2, 3, _networkDays),
];

const CellValue _outOfRange = ErrorValue(FormulaError.number);

CellValue _whole(int value) => NumberValue(value.toDouble());

CellValue _today(Arguments a) {
  final now = a.evaluator.now;
  return now == null ? _outOfRange : DateValue.ofDay(now.day)!;
}

CellValue _now(Arguments a) => a.evaluator.now ?? _outOfRange;

CellValue _date(Arguments a) {
  final year = a.integer(0);
  final month = a.integer(1);
  final day = a.integer(2);
  // Past these no month or day brings the date back into range.
  if (year < 0 || year > 9999 || month.abs() > 200000 || day.abs() > 4000000) return _outOfRange;
  return DateValue.ofDay(dayNumber(year < 1900 ? year + 1900 : year, month, 1) + day - 1) ?? _outOfRange;
}

CellValue _year(Arguments a) => _whole(a.date(0).year);
CellValue _month(Arguments a) => _whole(a.date(0).month);
CellValue _day(Arguments a) => _whole(a.date(0).dayOfMonth);

CellValue _weekday(Arguments a) {
  final weekday = weekdayOf(a.date(0).day);
  final type = a.length > 1 ? a.integer(1) : 1;
  return switch (type) {
    1 => _whole((weekday + 1) % 7 + 1),
    2 => _whole(weekday + 1),
    3 => _whole(weekday),
    >= 11 && <= 17 => _whole((weekday - (type - 11)) % 7 + 1),
    _ => _outOfRange,
  };
}

CellValue _eDate(Arguments a) => _shifted(a, endOfMonth: false);
CellValue _eoMonth(Arguments a) => _shifted(a, endOfMonth: true);

CellValue _shifted(Arguments a, {required bool endOfMonth}) {
  final date = a.date(0);
  final months = a.integer(1);
  if (months.abs() > 120000) return _outOfRange;
  final total = date.year * 12 + date.month - 1 + months;
  final year = total ~/ 12;
  final month = total % 12 + 1;
  if (year < 1900 || year > 9999) return _outOfRange;
  final last = daysInMonth(year, month);
  return DateValue.of(year, month, endOfMonth || date.dayOfMonth > last ? last : date.dayOfMonth) ?? _outOfRange;
}

CellValue _dateDif(Arguments a) {
  final start = a.date(0);
  final end = a.date(1);
  final unit = a.text(2).toUpperCase();
  if (!const {'D', 'M', 'Y', 'YM'}.contains(unit)) return const ErrorValue(FormulaError.value);
  if (start.day > end.day) return _outOfRange;
  if (unit == 'D') return _whole(end.day - start.day);
  final months = (end.year - start.year) * 12 + end.month - start.month - (end.dayOfMonth < start.dayOfMonth ? 1 : 0);
  return _whole(switch (unit) {
    'M' => months,
    'Y' => months ~/ 12,
    _ => months % 12,
  });
}

CellValue _networkDays(Arguments a) {
  final start = a.date(0).day;
  final end = a.date(1).day;
  final from = start < end ? start : end;
  final to = start < end ? end : start;
  final holidays = a.keep(() => <int>{});
  void holiday(CellValue value) {
    // A holiday that isn't a date is wrong, not the number it converts to.
    if (value is BooleanValue) throw const FormulaFailure(FormulaError.value);
    if (value is BlankValue) return;
    final day = a.evaluator.toDate(value).day;
    if (day < from || day > to || weekdayOf(day) > 4) return;
    a.meter.charge(10); // What a set costs to grow.
    holidays.add(day);
  }

  if (a.length > 2) {
    if (a.isReference(2)) {
      a.visit(a.range(2), (row, column, value) {
        holiday(value);
        return true;
      });
    } else {
      final value = a.scalar(2);
      a.once(() => holiday(value));
    }
  }
  var days = (to - from + 1) ~/ 7 * 5;
  for (var day = from + (to - from + 1) ~/ 7 * 7; day <= to; day++) {
    if (weekdayOf(day) < 5) days++;
  }
  days -= holidays.length;
  return _whole(start <= end ? days : -days);
}
