// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../engine/calculation.dart';
import '../engine/decimal.dart';
import '../engine/value.dart';
import 'sheet_cell.dart';
import 'sheet_data.dart';
import 'sheet_style.dart';

/// What a formula cell shows until its result is there.
const String pendingText = '…';

/// What a cell shows that only a newer version can read.
const String opaqueText = '?';

/// The values the cells of a box show: their own, or their formula's result.
final class ShownValues {
  const ShownValues(this.data, [this.results]);

  final SheetData data;

  /// The results for [data]; null while there are none.
  final CalculationResult? results;

  /// Null for a blank cell and for a formula without a result.
  CellValue? valueAt(int sheet, int row, int column) =>
      _value(data.sheets[sheet].cellAt(row, column), sheet, row, column);

  /// The text the cell shows.
  String textAt(int sheet, int row, int column) {
    final cell = data.sheets[sheet].cellAt(row, column);
    return cell == null ? '' : textOf(cell, sheet, row, column);
  }

  /// The text of [cell], which is at that place.
  String textOf(SheetCell cell, int sheet, int row, int column) {
    if (cell.isOpaque) return opaqueText;
    final value = _value(cell, sheet, row, column);
    if (value == null) return cell.content == null ? '' : pendingText;
    return formatValue(value, cell.style?.format);
  }

  CellValue? _value(SheetCell? cell, int sheet, int row, int column) => switch (cell?.engineContent) {
    null => null,
    FormulaContent() => results?.valueAt(sheet, row, column),
    final CellValue value => value,
  };
}

/// [value] as a cell with [format] shows it.
///
/// Dates are ISO. A number in a date format is the date with that serial
/// number, and `#NUM!` if there is none, as for the 60 that Excel shows as
/// 29 February 1900.
String formatValue(CellValue value, SheetNumberFormat? format) {
  final kind = format?.kind;
  switch (value) {
    case NumberValue(value: final number):
      if (kind == SheetFormatKind.date || kind == SheetFormatKind.datetime) {
        final date = DateValue.fromSerial(number);
        return date == null ? FormulaError.number.code : _dateText(date, kind);
      }
      return _numberText(number, format);
    case DateValue(:final serial):
      return switch (kind) {
        null || SheetFormatKind.date || SheetFormatKind.datetime => _dateText(value, kind),
        _ => _numberText(serial, format),
      };
    case _:
      return value.text;
  }
}

String _dateText(DateValue date, SheetFormatKind? kind) =>
    kind == SheetFormatKind.date || (kind == null && date.second == null)
    ? date.dateText
    : '${date.dateText} ${date.timeText}';

String _numberText(double number, SheetNumberFormat? format) {
  final decimals = format?.decimals;
  final text = switch (format?.kind) {
    SheetFormatKind.percent => '${decimals == null ? _percent(number) : fixedDecimal(number, decimals, shift: 2)}%',
    SheetFormatKind.currency => fixedDecimal(number, decimals ?? 2),
    SheetFormatKind.number when decimals != null => fixedDecimal(number, decimals),
    _ => generalNumber(number),
  };
  final grouped = format != null && format.grouping ? _grouped(text) : text;
  if (format?.kind != SheetFormatKind.currency) return grouped;
  final symbol = format?.currency ?? '';
  return grouped.startsWith('-') ? '-$symbol${grouped.substring(1)}' : '$symbol$grouped';
}

/// [number] with at most 15 significant digits, as Excel shows it: 0.3 for
/// 0.1 + 0.2.
String generalNumber(double number) {
  final rounded = double.parse(number.toStringAsPrecision(15));
  return shortestDecimal(rounded.isFinite ? rounded : number);
}

String _percent(double number) {
  final rounded = double.parse(number.toStringAsPrecision(15));
  return rounded.isFinite ? percentDigits(rounded) ?? fixedDecimal(number, 2, shift: 2) : shortestDecimal(number);
}

/// [number] × 100 in the fewest decimals that read back as [number]; null when
/// that takes more than 15.
String? percentDigits(double number) {
  for (var places = 0; places <= 15; places++) {
    final text = fixedDecimal(number, places, shift: 2);
    if (double.parse('${text}e-2') == number) return text;
  }
  return null;
}

final RegExp _groupStart = RegExp(r'(?<=\d)(?=(?:\d{3})+$)');

String _grouped(String text) {
  if (text.contains('e')) return text;
  final match = RegExp(r'^(-?)(\d+)(.*)$').firstMatch(text)!;
  return '${match[1]}${match[2]!.replaceAll(_groupStart, ',')}${match[3]}';
}
