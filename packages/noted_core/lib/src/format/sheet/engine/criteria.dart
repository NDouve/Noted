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
  Criterion._(this._operator, CellValue value, WorkMeter meter, {String? text})
    : _key = ComparisonKey(value, meter),
      _text = text == null ? null : WildcardPattern(text, meter);

  factory Criterion(CellValue value, WorkMeter meter) {
    if (value is! TextValue) {
      return Criterion._(BinaryOperator.equal, value is BlankValue ? const TextValue('') : value, meter);
    }
    final text = value.value;
    final operator = _operators.where((operator) => text.startsWith(operator.symbol)).firstOrNull;
    final operand = operator == null ? text : text.substring(operator.symbol.length);
    meter.charge(text.length);
    return Criterion._(operator ?? BinaryOperator.equal, _typed(operand), meter, text: operand);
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
  final ComparisonKey _key;

  /// The text to match cells that hold text, when the criterion is one.
  final WildcardPattern? _text;

  static CellValue _typed(String text) {
    final number = parseDecimal(text);
    if (number != null && number.isFinite) return NumberValue(number);
    if (DateValue.tryParse(text) case final date?) return date;
    if (booleanOf(text) case final boolean?) return BooleanValue(boolean);
    return TextValue(text);
  }

  /// Whether a blank cell matches.
  bool get matchesBlank => switch (_operator) {
    BinaryOperator.equal => _isEmpty,
    BinaryOperator.notEqual => !_isEmpty,
    _ => false,
  };

  bool get _isEmpty => _key.value == const TextValue('');

  /// Whether a match has paused, so the next call goes on with it.
  bool get isPaused => _text?.isPaused ?? false;

  /// Whether a cell matches. A cell with an error never does. It may pause;
  /// the same call then goes on.
  bool matches(CellValue cell, WorkMeter meter) {
    if (!isPaused) meter.charge();
    if (cell is ErrorValue) return false;
    if (cell is BlankValue) return matchesBlank;
    switch (_operator) {
      case BinaryOperator.equal:
        return _equals(cell, meter);
      case BinaryOperator.notEqual:
        return !_equals(cell, meter);
      default:
        // The key comes first, so the order is the other way round.
        final order = _key.compareTo(cell, meter);
        if (order == null) return false;
        return switch (_operator) {
          BinaryOperator.less => order > 0,
          BinaryOperator.lessOrEqual => order >= 0,
          BinaryOperator.greater => order < 0,
          _ => order <= 0,
        };
    }
  }

  bool _equals(CellValue cell, WorkMeter meter) {
    final text = _text;
    return cell is TextValue && text != null ? text.matches(cell.value, meter) : _key.equals(cell, meter);
  }
}
