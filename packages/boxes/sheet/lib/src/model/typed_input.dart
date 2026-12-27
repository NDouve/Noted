// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowCsvUnguard;

import '../engine/decimal.dart';
import '../engine/value.dart';
import 'cell_text.dart';
import 'sheet_cell.dart';
import 'sheet_style.dart';

/// What typing a text into a cell gives.
final class TypedInput {
  const TypedInput(this.content, [this.format]);

  /// Null to clear the cell.
  final CellContent? content;

  /// The format the text was written in, for a cell without one.
  final SheetNumberFormat? format;
}

final RegExp _number = RegExp(r'^([+-]?)(\d+|\d{1,3}(?:,\d{3})+)?(?:\.(\d*))?(?:[eE]([+-]?\d{1,4}))?$');
final RegExp _money = RegExp(r'^(-?)([$€£¥])([\d.].*)$');

typedef _Read = ({double value, int decimals});

/// The number [text] spells, times 10^[shift]; null when it isn't one, and
/// when a number would lose something of it: a leading zero, a digit past the
/// 15th, or all of a size too large or small. With [long] any count of digits
/// is a number if it has a point or an exponent.
_Read? _readNumber(String text, {int shift = 0, bool long = false}) {
  if (text.length > 64) return null;
  final match = _number.firstMatch(text);
  if (match == null) return null;
  final whole = (match[2] ?? '').replaceAll(',', '');
  final fraction = match[3] ?? '';
  if (whole.isEmpty && fraction.isEmpty) return null;
  if (whole.length > 1 && whole.startsWith('0')) return null;
  final significant = '$whole$fraction'.replaceFirst(RegExp('^0+'), '');
  final plain = match[3] == null && match[4] == null;
  if ((plain || !long) && significant.length > 15) return null;
  final exponent = int.parse(match[4] ?? '0') + shift;
  final value = double.parse('${match[1]}${whole.isEmpty ? '0' : whole}.${fraction}0e$exponent');
  if (!value.isFinite || (significant.isNotEmpty && value.abs() < 2.3e-308)) return null;
  return (value: value, decimals: fraction.length);
}

/// Reads [text] as typed into a cell. What isn't surely something else is
/// text. A number of more than 15 digits is text, unless [long], for the edit of
/// a cell that holds one ([isLongNumber]), and it has a point or an exponent.
TypedInput readTyped(String text, {bool long = false}) {
  if (text.isEmpty) return const TypedInput(null);
  if (text.startsWith('=')) return TypedInput(FormulaContent(text));
  if (text.startsWith("'")) return TypedInput(TextValue(text.substring(1)));
  switch (text.toUpperCase()) {
    case 'TRUE':
      return const TypedInput(BooleanValue(true));
    case 'FALSE':
      return const TypedInput(BooleanValue(false));
  }
  if (_readNumber(text, long: long) case final read?) return TypedInput(NumberValue(read.value));
  if (text.endsWith('%')) {
    if (_readNumber(text.substring(0, text.length - 1), shift: -2) case final read?) {
      return TypedInput(
        NumberValue(read.value),
        SheetNumberFormat(SheetFormatKind.percent, decimals: _within(read.decimals)),
      );
    }
  }
  if (_money.firstMatch(text) case final match?) {
    if (_readNumber('${match[1]}${match[3]}') case final read?) {
      return TypedInput(
        NumberValue(read.value),
        SheetNumberFormat(
          SheetFormatKind.currency,
          decimals: read.decimals == 0 ? 0 : _within(read.decimals < 2 ? 2 : read.decimals),
          grouping: true,
          currency: match[2],
        ),
      );
    }
  }
  return TypedInput(DateValue.tryParse(text) ?? TextValue(text));
}

int _within(int decimals) => decimals > SheetNumberFormat.maxDecimals ? SheetNumberFormat.maxDecimals : decimals;

/// Reads one field of pasted text: as typed, but a formula stays text, a text
/// that Noted or a CSV export guarded with a `'` is that text, and any other
/// `'` stays.
TypedInput readPasted(String field) {
  final unguarded = flowCsvUnguard(field);
  if (unguarded != field) return TypedInput(TextValue(unguarded));
  if (field.startsWith('=') || field.startsWith("'")) return TypedInput(TextValue(field));
  return readTyped(field);
}

/// Reads one field of an imported CSV or TSV file. Only what stays the same is
/// a number, a date or a boolean: `+45`, `1,234` and `true` are text.
CellContent? readImported(String field) {
  if (field.isEmpty) return null;
  final unguarded = flowCsvUnguard(field);
  if (unguarded != field) return TextValue(unguarded);
  if (field == 'TRUE') return const BooleanValue(true);
  if (field == 'FALSE') return const BooleanValue(false);
  if (!field.startsWith('+') && !field.contains(',')) {
    if (_readNumber(field) case final read?) return NumberValue(read.value);
  }
  return DateValue.tryParse(field) ?? TextValue(field);
}

/// Whether [cell] holds a number the editor shows with more digits than a typed
/// number may have.
bool isLongNumber(SheetCell? cell) =>
    cell?.content is NumberValue && readTyped(editTextOf(cell)).content is TextValue;

/// The text the cell editor starts with. Typed again, it gives the same
/// content wherever typing can.
String editTextOf(SheetCell? cell) {
  switch (cell?.content) {
    case null:
      return '';
    case FormulaContent(:final source):
      return source;
    case TextValue(:final value):
      final read = readTyped(value).content;
      return value.isEmpty || read is TextValue && read.value == value ? value : "'$value";
    case NumberValue(:final value):
      if (cell!.style?.format?.kind == SheetFormatKind.percent) {
        final percent = percentDigits(value);
        if (percent != null && readTyped('$percent%').content == cell.content) return '$percent%';
      }
      return shortestDecimal(value);
    case final CellValue value:
      return value.text;
  }
}
