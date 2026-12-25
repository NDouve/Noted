// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/data_value.dart';
import '../data/query.dart' show DateBucket;

/// A date on an axis: its short name, and what is written under the first one
/// and where it changes.
typedef DateTick = ({double at, String text, String? under});

const List<String> _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

const double _daySeconds = 86400;

/// The days from 1970 to a date or an instant.
double? daysOf(Object? value) => switch (value) {
  final DataDate date => date.day.toDouble(),
  final DataTime time => time.date.day + time.microsecond / (_daySeconds * 1000000),
  _ => null,
};

/// The name of a [bucket] that begins on [date], or null when the date itself
/// is its name.
String? bucketText(DateBucket? bucket, DataDate date) {
  final (:year, :month, day: _) = date.parts;
  return switch (bucket) {
    DateBucket.month => '${_months[month - 1]} $year',
    DateBucket.quarter => 'Q${(month + 2) ~/ 3} $year',
    _ => null,
  };
}

({String text, String under}) shortDate(DataDate date, DateBucket? bucket) {
  final (:year, :month, :day) = date.parts;
  return (
    text: switch (bucket) {
      DateBucket.month => _months[month - 1],
      DateBucket.quarter => 'Q${(month + 2) ~/ 3}',
      _ => '$day ${_months[month - 1]}',
    },
    under: '$year',
  );
}

/// The round dates from [low] to [high], in days: at most about [most], and no
/// closer than a [bucket], or a day when the values have no time.
List<DateTick> dateTicks(double low, double high, {required int most, DateBucket? bucket, bool hasTime = false}) {
  final rough = (high - low) / most;
  final ticks = <DateTick>[];
  String? under;
  void add(double at, String text, String group) {
    if (at < low - 1e-9 || at > high + 1e-9) return;
    ticks.add((at: at, text: text, under: group == under ? null : group));
    under = group;
  }

  if (hasTime && rough <= 0.5) {
    const steps = [1, 5, 15, 30, 60, 300, 900, 1800, 3600, 10800, 21600, 43200];
    final step = steps.firstWhere((step) => step >= rough * _daySeconds - 1e-6, orElse: () => 43200);
    for (var i = (low * _daySeconds / step - 1e-6).ceil(); i * step <= high * _daySeconds + 1e-6; i++) {
      final seconds = i * step, day = (seconds / _daySeconds).floor();
      final rest = seconds - day * _daySeconds.toInt(), date = DataDate(day);
      String two(int value) => '$value'.padLeft(2, '0');
      add(
        seconds / _daySeconds,
        '${two(rest ~/ 3600)}:${two(rest ~/ 60 % 60)}${step < 60 ? ':${two(rest % 60)}' : ''}',
        '${shortDate(date, null).text} ${date.parts.year}',
      );
    }
    return ticks;
  }
  final isDaily = bucket == null || bucket == DateBucket.day;
  if (rough <= 14 && (isDaily || bucket == DateBucket.week)) {
    final step = [
      if (isDaily) ...const [1, 2],
      7,
      14,
    ].firstWhere((step) => step >= rough);
    // 1970-01-05 was a Monday.
    final offset = step >= 7 ? 4 : 0;
    for (var i = ((low - offset) / step - 1e-9).ceil(); i * step + offset <= high + 1e-9; i++) {
      final date = DataDate(i * step + offset), short = shortDate(date, null);
      add(date.day.toDouble(), short.text, short.under);
    }
    return ticks;
  }
  // Months, and years as twelve of them.
  final roughMonths = rough / 30.5;
  final isQuarterly = bucket == DateBucket.quarter;
  var step = [if (!isQuarterly) 1, 3, 6].firstWhere((step) => step >= roughMonths, orElse: () => 0);
  if (step == 0) {
    step = 12;
    for (var i = 0; step < roughMonths; i++) {
      step = i % 3 == 1 ? step ~/ 2 * 5 : step * 2;
    }
  }
  final from = DataDate(low.floor()).parts, to = DataDate(high.ceil()).parts;
  final first = from.year * 12 + from.month - 1, last = to.year * 12 + to.month - 1;
  for (var month = (first / step).ceil() * step; month <= last; month += step) {
    final date = DataDate.of(month ~/ 12, month % 12 + 1, 1);
    if (date == null) continue;
    final short = shortDate(date, isQuarterly ? bucket : DateBucket.month);
    if (step >= 12) {
      ticks.add((at: date.day.toDouble(), text: short.under, under: null));
    } else {
      add(date.day.toDouble(), short.text, short.under);
    }
  }
  return [
    for (final tick in ticks)
      if (tick.at >= low - 1e-9 && tick.at <= high + 1e-9) tick,
  ];
}
