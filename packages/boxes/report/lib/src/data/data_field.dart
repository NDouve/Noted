// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'source_table.dart';
import 'data_value.dart';
import 'report_limits.dart';
import 'run_token.dart';

/// What the values of a field are read as.
enum FieldType {
  text,
  number,
  integer,
  boolean,

  /// A civil date.
  date,

  /// An instant; its text needs an offset from UTC.
  datetime;

  bool get isNumeric => this == number || this == integer;

  bool get isTemporal => this == date || this == datetime;

  /// The type of a field of this type whose column is found again, with values
  /// that look like [now]: text stays, and so does which kind of number it is.
  FieldType foundAgain(FieldType now) => this == text || (isNumeric && now.isNumeric) ? this : now;
}

/// A column of a table, and the type its values are read as.
final class DataField {
  const DataField({required this.id, required this.name, required this.type, this.nth = 0, this.of = 1, this.unit});

  final String id;

  /// [TableColumn.name], [TableColumn.nth] and [TableColumn.of] when the field
  /// was picked.
  final String name;
  final int nth;
  final int of;
  final FieldType type;
  final String? unit;

  /// The index of the field's column in [table], or null when the table
  /// doesn't have it, or has another number of columns with its name: one that
  /// came or went may have moved its place to another column.
  int? columnIn(SourceTable table) {
    final index = table.columns.indexWhere((column) => column.name == name && column.nth == nth && column.of == of);
    return index < 0 ? null : index;
  }
}

/// [value] as a value of [type]: null when there is none, a [DataFault] when
/// it doesn't fit.
///
/// Text converts by fixed rules, never those of the device: numbers in ASCII
/// digits with a point and an exponent, `true` and `false` in any case, ISO
/// dates. Empty text is no value, except in a text field. Any value converts to
/// text.
Object? convertValue(FieldType type, Object? value) {
  if (value == null || value is DataFault) return value;
  if (value is String && type != FieldType.text) {
    if (value.isEmpty) return null;
    return switch (type) {
      FieldType.boolean => switch (value.toLowerCase()) {
        'true' => true,
        'false' => false,
        _ => _misfit,
      },
      FieldType.date => DataDate.parse(value) ?? _misfit,
      FieldType.datetime => DataTime.parse(value) ?? _misfit,
      _ => _numberIn(value, type),
    };
  }
  return switch (type) {
    FieldType.text => value is String ? value : valueText(value),
    FieldType.number => value is double && value.isFinite ? unsignedZero(value) : _misfit,
    FieldType.integer => value is double && _isInteger(value) ? unsignedZero(value) : _misfit,
    FieldType.boolean => value is bool ? value : _misfit,
    FieldType.date => value is DataDate ? value : _misfit,
    FieldType.datetime => value is DataTime ? value : _misfit,
  };
}

/// The type of each column of [table]: the one that all its values have, else
/// text. Null when the run was cancelled.
///
/// Whole numbers are [FieldType.number]: the next one may have a fraction. A
/// field is [FieldType.integer] only when the user says so.
///
/// Text counts as a number only in a table that [SourceTable.isUntyped], and
/// not with a leading zero or plus sign: those are identifiers, and would lose
/// it. In a table that [PointsMayGroup], `1.234` could be 1.234 or 1234, so its
/// column is text unless a value such as `1.5` or `1e3` proves that the point is
/// a decimal mark. An integer proves nothing.
Future<List<FieldType>?> inferTypes(
  SourceTable table, {
  RunToken? token,
  ReportLimits limits = const ReportLimits(),
}) async {
  final run = token ?? RunToken();
  final width = table.columns.length, rows = table.rowCount;
  limits.checkTable(rows, width);
  if (run.isCancelled) return null;
  final pointsMayGroup = table is PointsMayGroup && (table as PointsMayGroup).pointsMayGroup;
  final guesses = [for (var i = 0; i < width; i++) _Guess(table.isUntyped, pointsMayGroup)];
  for (var row = 0; row < rows; row++) {
    if (row > 0 && row % ReportLimits.rowsPerSlice == 0 && !await run.pause()) return null;
    for (var column = 0; column < width; column++) {
      guesses[column].add(table.valueAt(row, column));
    }
    run.work += width;
  }
  return [for (final guess in guesses) guess.type];
}

/// Whether the numbers of a field read as years, for as long as they come in:
/// there is one, and each is whole and from 1800 to 2199.
final class YearCheck {
  bool _hasValue = false;

  /// Whether a value came by that isn't a year.
  bool get isRefuted => _isRefuted;
  bool _isRefuted = false;

  bool get isYears => _hasValue && !_isRefuted;

  /// Takes a converted value. One that isn't a number says nothing.
  void add(Object? value) {
    if (value is! double) return;
    _hasValue = true;
    if (value < 1800 || value > 2199 || value != value.truncateToDouble()) _isRefuted = true;
  }
}

/// Which columns of [table], of these [types], read as years. Null when the run
/// was cancelled.
Future<Set<int>?> yearColumns(SourceTable table, List<FieldType> types, {RunToken? token}) async {
  final run = token ?? RunToken(), found = <int>{};
  for (final (column, type) in types.indexed) {
    if (!type.isNumeric) continue;
    final check = YearCheck();
    for (var row = 0; row < table.rowCount && !check.isRefuted; row++) {
      if (row > 0 && row % ReportLimits.rowsPerSlice == 0 && !await run.pause()) return null;
      run.work++;
      check.add(convertValue(type, table.valueAt(row, column)));
    }
    if (check.isYears) found.add(column);
  }
  return found;
}

const DataFault _misfit = DataFault('type');

/// The types that every value so far fits.
final class _Guess {
  _Guess(this.untyped, this.pointsMayGroup);

  final bool untyped;
  final bool pointsMayGroup;
  FieldType? _type;

  /// Whether a number with a point or an exponent came by that can't be grouped
  /// thousands.
  bool _provesPoint = false;

  FieldType get type {
    final type = _type ?? FieldType.text;
    if (type == FieldType.integer) return FieldType.number;
    return type == FieldType.number && pointsMayGroup && !_provesPoint ? FieldType.text : type;
  }

  void add(Object? value) {
    final before = _type;
    if (before == FieldType.text || value == null || value == '' || value is DataFault) return;
    final next = _typeOf(value);
    if (pointsMayGroup && next == FieldType.number && !_grouped.hasMatch('$value')) _provesPoint = true;
    if (before == null || before == next) {
      _type = next;
    } else {
      _type = before.isNumeric && next.isNumeric ? FieldType.number : FieldType.text;
    }
  }

  FieldType _typeOf(Object value) {
    if (value is! String) {
      return switch (value) {
        final double number => _isInteger(number) ? FieldType.integer : FieldType.number,
        bool() => FieldType.boolean,
        DataDate() => FieldType.date,
        DataTime() => FieldType.datetime,
        _ => FieldType.text,
      };
    }
    if (DataDate.parse(value) != null) return FieldType.date;
    if (DataTime.parse(value) != null) return FieldType.datetime;
    if (!untyped || value.length > longestNumber) return FieldType.text;
    if (convertValue(FieldType.boolean, value) is bool) return FieldType.boolean;
    if (_identifier.hasMatch(value) || convertValue(FieldType.number, value) is! double) return FieldType.text;
    return _wholeDigits.hasMatch(value) ? FieldType.integer : FieldType.number;
  }

  static final RegExp _identifier = RegExp(r'^ *(?:\+|-?0[0-9])');

  /// `1.234` and `12.500.000`, but not `0.500`: no grouped number starts with 0.
  static final RegExp _grouped = RegExp(r'^ *-?[1-9][0-9]{0,2}(?:\.[0-9]{3})+ *$');
  static final RegExp _wholeDigits = RegExp(r'^ *-?[0-9]+ *$');
}

/// The characters a number can have. A pattern that runs over megabytes of
/// digits exhausts the stack of the expression engine.
const int longestNumber = 1000;

final RegExp _number = RegExp(r'^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$');

Object? _numberIn(String text, FieldType type) {
  var start = 0, end = text.length;
  while (start < end && text.codeUnitAt(start) == 0x20) {
    start++;
  }
  while (end > start && text.codeUnitAt(end - 1) == 0x20) {
    end--;
  }
  if (start == end) return null;
  if (end - start > longestNumber) return _misfit;
  final digits = text.substring(start, end);
  final match = _number.firstMatch(digits);
  final value = match == null ? null : exactNumber(digits, hasExponent: match[1] != null);
  return value == null || (type == FieldType.integer && !_isInteger(value)) ? _misfit : value;
}

/// The number that [digits] write, or null when a double can't hold it: it
/// isn't finite, or it is written out in full and beyond [maxExactInteger], where a
/// double would change its last digits without a word. With an exponent it is
/// taken as rounded already.
double? exactNumber(String digits, {required bool hasExponent}) {
  final value = double.parse(digits);
  return value.isFinite && (hasExponent || value.abs() <= maxExactInteger) ? unsignedZero(value) : null;
}

bool _isInteger(double value) => value.abs() <= maxExactInteger && value == value.truncateToDouble();
