// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'decimal.dart';
import 'evaluator.dart';
import 'formula.dart';
import 'limits.dart';
import 'text.dart';
import 'value.dart';

/// The condition of `COUNTIF`, `SUMIFS` and the like: a value, or a text such
/// as `">=5"` or `"a*"`.
final class Criterion {
  Criterion._(this._operator, this._value, {String? text}) : _text = text == null ? null : WildcardPattern(text);

  factory Criterion(CellValue value) {
    if (value is! TextValue) {
      return Criterion._(BinaryOperator.equal, value is BlankValue ? const TextValue('') : value);
    }
    final text = value.value;
    final operator = _operators.where((operator) => text.startsWith(operator.symbol)).firstOrNull;
    final operand = operator == null ? text : text.substring(operator.symbol.length);
    return Criterion._(operator ?? BinaryOperator.equal, _typed(operand), text: operand);
  }

  /// The longer signs first.
  static const List<BinaryOperator> _operators = [
    BinaryOperator.lessOrEqual,
    BinaryOperator.greaterOrEqual,
    BinaryOperator.notEqual,
    BinaryOperator.equal,
    BinaryOperator.less,
    BinaryOperator.greater,
  ];

  final BinaryOperator _operator;

  /// The value to compare with, read from the text where it spells a number,
  /// a boolean or a date.
  final CellValue _value;

  /// The text to match cells that hold text, when the criterion is one.
  final WildcardPattern? _text;

  static CellValue _typed(String text) {
    final number = parseDecimal(text);
    if (number != null && number.isFinite) return NumberValue(number);
    if (DateValue.tryParse(text) case final date?) return date;
    return switch (text.toUpperCase()) {
      'TRUE' => const BooleanValue(true),
      'FALSE' => const BooleanValue(false),
      _ => TextValue(text),
    };
  }

  /// Whether a blank cell matches.
  late final bool matchesBlank = matches(const BlankValue(), WorkMeter(1 << 20));

  /// Whether a cell matches. A cell with an error never does.
  bool matches(CellValue cell, WorkMeter meter) {
    meter.charge();
    if (cell is ErrorValue) return false;
    switch (_operator) {
      case BinaryOperator.equal:
        return _equals(cell, meter);
      case BinaryOperator.notEqual:
        return !_equals(cell, meter);
      default:
        if (cell is BlankValue) return false;
        final order = compareSameKind(cell, _value, meter);
        if (order == null) return false;
        return switch (_operator) {
          BinaryOperator.less => order < 0,
          BinaryOperator.lessOrEqual => order <= 0,
          BinaryOperator.greater => order > 0,
          _ => order >= 0,
        };
    }
  }

  bool _equals(CellValue cell, WorkMeter meter) {
    if (cell is BlankValue) return _value == const TextValue('');
    if (cell is TextValue) return _text?.matches(cell.value, meter) ?? _value == cell;
    return compareSameKind(cell, _value, meter) == 0;
  }
}
