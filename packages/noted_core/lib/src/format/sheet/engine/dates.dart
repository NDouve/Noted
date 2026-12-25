// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The day before 1900-01-01, day 0 of [dayNumber].
final DateTime _dayZero = DateTime.utc(1899, 12, 31);

/// The [dayNumber] of 9999-12-31.
const int lastDay = 2958464;

/// Days since 1899-12-31 on the real calendar. [month] and [day] past their
/// range carry over.
int dayNumber(int year, int month, int day) => DateTime.utc(year, month, day).difference(_dayZero).inDays;

/// The year, month and day of a [dayNumber].
({int year, int month, int day}) civilOf(int dayNumber) {
  final date = _dayZero.add(Duration(days: dayNumber));
  return (year: date.year, month: date.month, day: date.day);
}

int daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;

/// Monday 0 to Sunday 6.
int weekdayOf(int dayNumber) => (dayNumber - 1) % 7; // 1900-01-01 was a Monday.
