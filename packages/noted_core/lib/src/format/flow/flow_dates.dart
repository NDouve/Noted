// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Flow dates are whole days, `yyyy-mm-dd`, with `end` inclusive. The code
// works on day numbers (days since 1970-01-01 in UTC), so there is no time
// zone or daylight-saving error.

const int _msPerDay = 24 * 60 * 60 * 1000;

final RegExp _datePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// The day number of [text] (`yyyy-mm-dd`), or null when it isn't a real
/// date (`2026-02-30` is refused).
int? parseFlowDate(String text) {
  final m = _datePattern.firstMatch(text);
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  final t = DateTime.utc(y, mo, d);
  if (t.year != y || t.month != mo || t.day != d) return null;
  return t.millisecondsSinceEpoch ~/ _msPerDay;
}

/// The UTC date of day number [day].
DateTime flowDateOf(int day) => DateTime.fromMillisecondsSinceEpoch(day * _msPerDay, isUtc: true);

/// Day number [day] as `yyyy-mm-dd`.
String formatFlowDate(int day) {
  final t = flowDateOf(day);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}';
}

/// The day number of the calendar date of [time] where it is (its own
/// year, month and day, whatever its time zone).
int flowDayOf(DateTime time) =>
    DateTime.utc(time.year, time.month, time.day).millisecondsSinceEpoch ~/ _msPerDay;

/// The weekday of day number [day]: 1 (Monday) to 7 (Sunday), as
/// [DateTime.weekday]. Day 0 was a Thursday.
int flowWeekday(int day) => (day + 3) % 7 + 1;

/// Saturdays and Sundays. CLDR weekend data is not used (a known limit).
bool isFlowWeekend(int day) => flowWeekday(day) >= DateTime.saturday;

// CLDR `weekData` `firstDay`, from `common/supplemental/supplementalData.xml`
// of CLDR release 48 (checked by flow_dates_cldr_test.dart when
// CLDR_SUPPLEMENTAL names that file). Every territory not listed starts on
// Monday (`001`).
const String flowWeekStartCldrVersion = '48';

const Set<String> _fridayStart = {'MV'};
const Set<String> _saturdayStart = {
  'AF', 'BH', 'DJ', 'DZ', 'EG', 'IQ', 'IR', 'JO', 'KW', 'LY', 'OM', 'QA', 'SD', 'SY', //
};
const Set<String> _sundayStart = {
  'AG', 'AS', 'BD', 'BR', 'BS', 'BT', 'BW', 'BZ', 'CA', 'CO', 'DM', 'DO', 'ET', 'GT', //
  'GU', 'HK', 'HN', 'ID', 'IL', 'IN', 'IS', 'JM', 'JP', 'KE', 'KH', 'KR', 'LA', 'MH', //
  'MM', 'MO', 'MT', 'MX', 'MZ', 'NI', 'NP', 'PA', 'PE', 'PH', 'PK', 'PR', 'PT', 'PY', //
  'SA', 'SG', 'SV', 'TH', 'TT', 'TW', 'UM', 'US', 'VE', 'VI', 'WS', 'YE', 'ZA', 'ZW', //
};

/// The territories whose week starts on each day other than Monday, for the
/// CLDR check: `fri`, `sat` and `sun`.
const Map<String, Set<String>> flowWeekStartTable = {
  'fri': _fridayStart,
  'sat': _saturdayStart,
  'sun': _sundayStart,
};

/// The first day of the week (1 Monday to 7 Sunday, as [DateTime.weekday])
/// for a locale with [language] and [region]. With no region: Sunday for
/// `en`, Monday otherwise.
int flowWeekStart(String language, String? region) {
  if (region == null || region.isEmpty) {
    return language.toLowerCase() == 'en' ? DateTime.sunday : DateTime.monday;
  }
  final r = region.toUpperCase();
  if (_sundayStart.contains(r)) return DateTime.sunday;
  if (_saturdayStart.contains(r)) return DateTime.saturday;
  if (_fridayStart.contains(r)) return DateTime.friday;
  return DateTime.monday;
}
