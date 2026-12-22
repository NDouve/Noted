// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'address.dart';
import 'decimal.dart';
import 'formula.dart';
import 'limits.dart';
import 'source.dart';
import 'text.dart';
import 'value.dart';

/// Thrown where an error value ends a formula or an argument, and caught at
/// the call that handles it or at the formula itself.
final class FormulaFailure implements Exception {
  const FormulaFailure(this.error);

  final FormulaError error;
}

/// Thrown inside a formula when its slice is spent. Evaluating the formula
/// again goes on from the calls it had finished.
final class EvaluationPaused implements Exception {
  const EvaluationPaused();
}

/// What the aggregate functions need of a rectangle, read once in a
/// calculation however many formulas ask.
final class RangeSummary {
  int count = 0;
  double sum = 0;
  double least = double.infinity;
  double greatest = double.negativeInfinity;

  /// Cells that aren't blank.
  int filled = 0;

  /// Cells that are neither blank nor an empty text.
  int visible = 0;
  FormulaError? firstError;
}

/// Evaluates the formulas of one calculation. Every formula a formula reads
/// has its result before it.
final class Evaluator {
  Evaluator({
    required this.source,
    required this.sheets,
    required this.now,
    required this.meter,
    required this.resultAt,
  });

  final SheetSource source;

  /// Each sheet's position by its folded name.
  final Map<String, int> sheets;

  /// The clock of this calculation; null when it is outside the date range.
  final DateValue? now;
  final WorkMeter meter;

  /// The result of the formula in the cell with this key.
  final CellValue Function(int key) resultAt;

  final Map<CellRange, RangeSummary> _summaries = {};

  /// The finished calls of the formula being evaluated, kept in case it
  /// pauses.
  final Map<FormulaCall, ({CellValue? value, FormulaFailure? failure})> _finished = {};
  int _pauses = 0;

  /// Past this many pauses a formula runs to its end, so what a pause throws
  /// away stays a small part of its work.
  static const int _maxPauses = 32;

  int _sheet = 0;

  /// The value of a formula in a cell of [sheet]. It may throw
  /// [EvaluationPaused]; the same call then goes on.
  CellValue evaluate(Formula formula, int sheet) {
    _sheet = sheet;
    CellValue value;
    try {
      final root = formula.root;
      value = root == null ? const ErrorValue(FormulaError.parse) : scalar(root);
      if (value is BlankValue) value = const NumberValue(0);
      if (value is TextValue) value = textResult(value.value);
    } on FormulaFailure catch (failure) {
      value = ErrorValue(failure.error);
    }
    _finished.clear();
    _pauses = 0;
    return value;
  }

  /// The single value of [node]; an error value is thrown.
  CellValue scalar(FormulaNode node) {
    meter.charge();
    final value = switch (node) {
      LiteralNode() => node.value,
      EmptyNode() => const BlankValue(),
      ChainNode() => _chain(node),
      SignNode() => _signed(node),
      PercentNode() => _percent(node),
      FormulaCall() => _call(node),
      FormulaReference() => _single(node),
    };
    if (value is ErrorValue) throw FormulaFailure(value.error);
    return value;
  }

  double number(FormulaNode node) => toNumber(scalar(node));

  CellValue _single(FormulaReference reference) {
    final range = rangeOf(reference);
    if (range.cells != 1) throw const FormulaFailure(FormulaError.value);
    return valueAt(range.sheet, range.top, range.left);
  }

  CellValue _signed(SignNode node) {
    if (!node.numeric) return scalar(node.operand);
    final value = number(node.operand);
    return NumberValue(node.negative ? -value : value);
  }

  CellValue _percent(PercentNode node) {
    var value = number(node.operand);
    for (var i = 0; i < node.count; i++) {
      value /= 100;
    }
    return NumberValue(value);
  }

  CellValue _chain(ChainNode node) {
    var left = scalar(node.first);
    for (final (:operator, :operand) in node.rest) {
      final right = scalar(operand);
      left = _binary(operator, left, right);
      if (left is ErrorValue) return left;
    }
    return left;
  }

  CellValue _binary(BinaryOperator operator, CellValue left, CellValue right) {
    switch (operator) {
      case BinaryOperator.power:
        return power(toNumber(left), toNumber(right));
      case BinaryOperator.multiply:
        return CellValue.number(toNumber(left) * toNumber(right));
      case BinaryOperator.divide:
        final dividend = toNumber(left);
        final divisor = toNumber(right);
        return divisor == 0 ? const ErrorValue(FormulaError.divisionByZero) : CellValue.number(dividend / divisor);
      case BinaryOperator.add:
        return CellValue.number(toNumber(left) + toNumber(right));
      case BinaryOperator.subtract:
        return CellValue.number(toNumber(left) - toNumber(right));
      case BinaryOperator.join:
        final a = left.text;
        final b = right.text;
        meter.charge(a.length + b.length);
        return a.length + b.length > FormulaLimits.textLength
            ? const ErrorValue(FormulaError.value)
            : TextValue('$a$b');
      case BinaryOperator.equal:
        return BooleanValue(_order(left, right) == 0);
      case BinaryOperator.notEqual:
        return BooleanValue(_order(left, right) != 0);
      case BinaryOperator.less:
        return BooleanValue(_order(left, right) < 0);
      case BinaryOperator.lessOrEqual:
        return BooleanValue(_order(left, right) <= 0);
      case BinaryOperator.greater:
        return BooleanValue(_order(left, right) > 0);
      case BinaryOperator.greaterOrEqual:
        return BooleanValue(_order(left, right) >= 0);
    }
  }

  static CellValue power(double base, double exponent) {
    if (base == 0 && exponent == 0) return const ErrorValue(FormulaError.number);
    if (base == 0 && exponent < 0) return const ErrorValue(FormulaError.divisionByZero);
    return CellValue.number(math.pow(base, exponent).toDouble());
  }

  /// Orders two values: numbers and dates, then text, then booleans. A blank
  /// is the other value's zero, empty text or `FALSE`.
  int _order(CellValue left, CellValue right) {
    if (left is BlankValue && right is BlankValue) return 0;
    if (left is BlankValue) return compareSameKind(_zeroOf(right), right, meter)!;
    if (right is BlankValue) return compareSameKind(left, _zeroOf(left), meter)!;
    return compareSameKind(left, right, meter) ?? _rank(left) - _rank(right);
  }

  static CellValue _zeroOf(CellValue value) => switch (value) {
    TextValue() => const TextValue(''),
    BooleanValue() => const BooleanValue(false),
    _ => const NumberValue(0),
  };

  static int _rank(CellValue value) => switch (value) {
    TextValue() => 1,
    BooleanValue() => 2,
    _ => 0,
  };

  CellValue _call(FormulaCall call) {
    final function = call.function;
    if (function == null) throw const FormulaFailure(FormulaError.name);
    final arguments = call.arguments;
    if (arguments.length < function.least || arguments.length > function.most) {
      throw const FormulaFailure(FormulaError.value);
    }
    var outcome = _finished[call];
    if (outcome == null) {
      try {
        outcome = (value: function.evaluate(Arguments(this, arguments)), failure: null);
      } on FormulaFailure catch (failure) {
        meter.charge(10);
        outcome = (value: null, failure: failure);
      }
      if (meter.sliceEnd != null) _finished[call] = outcome;
      if (meter.sliceSpent && _pauses < _maxPauses) {
        _pauses++;
        throw const EvaluationPaused();
      }
    }
    if (outcome.failure case final failure?) throw failure;
    return outcome.value!;
  }

  /// The cells [reference] names; `#REF!` when its sheet doesn't exist.
  CellRange rangeOf(FormulaReference reference) {
    final name = reference.sheet;
    final sheet = name == null ? _sheet : sheets[foldText(name)];
    if (sheet == null) throw const FormulaFailure(FormulaError.reference);
    return reference.range(sheet);
  }

  CellValue valueAt(int sheet, int row, int column) {
    meter.charge();
    return _valueOf(source.cellAt(sheet, row, column), sheet, row, column);
  }

  CellValue _valueOf(CellContent? content, int sheet, int row, int column) => switch (content) {
    null => const BlankValue(),
    FormulaContent() => resultAt(cellKey(sheet, row, column)),
    NumberValue(:final value) when !value.isFinite => const ErrorValue(FormulaError.number),
    final CellValue value => value,
  };

  /// Visits the cells of [range] that aren't blank, row by row, until [visit]
  /// gives false.
  void visit(CellRange range, bool Function(int row, int column, CellValue value) visit) {
    visitPopulated(source, meter, range, (row, column, content) {
      final value = _valueOf(content, range.sheet, row, column);
      return value is BlankValue || visit(row, column, value);
    });
  }

  RangeSummary summary(CellRange range) {
    final known = _summaries[range];
    if (known != null) {
      meter.charge();
      return known;
    }
    final summary = RangeSummary();
    visit(range, (row, column, value) {
      summary.filled++;
      if (value is! TextValue || value.value.isNotEmpty) summary.visible++;
      if (value is ErrorValue) summary.firstError ??= value.error;
      final number = numericOf(value);
      if (number != null) {
        summary
          ..count += 1
          ..sum += number
          ..least = math.min(summary.least, number)
          ..greatest = math.max(summary.greatest, number);
      }
      return true;
    });
    if (range.cells > 1) _summaries[range] = summary;
    return summary;
  }
}

/// Visits the populated cells of [range], counting each, and a sixteenth of a
/// unit for each row the source has to look at.
void visitPopulated(SheetSource source, WorkMeter meter, CellRange range, CellVisitor visit) {
  final end = math.min(range.bottom, source.rowCount(range.sheet) - 1);
  if (end < range.top) return;
  meter.charge(1 + (end - range.top) ~/ 16);
  source.visitCells(
    range.sheet,
    top: range.top,
    left: range.left,
    bottom: end,
    right: range.right,
    visit: (row, column, content) {
      meter.charge();
      return visit(row, column, content);
    },
  );
}

/// The arguments of a call, evaluated when a function asks.
final class Arguments {
  const Arguments(this.evaluator, this.nodes);

  final Evaluator evaluator;
  final List<FormulaNode> nodes;

  WorkMeter get meter => evaluator.meter;

  int get length => nodes.length;

  /// Whether the argument is there and not left empty.
  bool has(int i) => i < nodes.length && nodes[i] is! EmptyNode;

  CellValue scalar(int i) => evaluator.scalar(nodes[i]);

  double number(int i) => evaluator.number(nodes[i]);

  /// A number without its fraction, kept in the range an int holds exactly on
  /// every platform.
  int integer(int i) => number(i).clamp(-9e15, 9e15).truncate();

  bool logical(int i) => toLogical(scalar(i));

  /// The argument as text, its length counted as work.
  String text(int i) {
    final text = scalar(i).text;
    meter.charge(text.length);
    return text;
  }

  DateValue date(int i) => toDate(scalar(i));

  /// The value of a chosen argument: a blank is 0.
  CellValue chosen(int i) => orZero(scalar(i));

  /// The cells of a reference argument; null for any other expression.
  CellRange? reference(int i) => switch (nodes[i]) {
    final FormulaReference reference => evaluator.rangeOf(reference),
    _ => null,
  };

  /// The cells of an argument that must be a reference.
  CellRange range(int i) {
    if (nodes[i] case LiteralNode(value: ErrorValue(:final error))) throw FormulaFailure(error);
    return reference(i) ?? (throw const FormulaFailure(FormulaError.value));
  }
}

CellValue orZero(CellValue value) => value is BlankValue ? const NumberValue(0) : value;

CellValue textResult(String text) =>
    text.length > FormulaLimits.textLength ? const ErrorValue(FormulaError.value) : TextValue(text);

/// The number of a number or date; null for any other value.
double? numericOf(CellValue value) => switch (value) {
  NumberValue(:final value) => value,
  DateValue(:final serial) => serial,
  _ => null,
};

double toNumber(CellValue value) {
  final number = switch (value) {
    NumberValue(:final value) => value,
    DateValue(:final serial) => serial,
    BlankValue() => 0.0,
    BooleanValue(:final value) => value ? 1.0 : 0.0,
    TextValue(:final value) => parseDecimal(value) ?? (throw const FormulaFailure(FormulaError.value)),
    ErrorValue(:final error) => throw FormulaFailure(error),
  };
  return number.isFinite ? number : throw const FormulaFailure(FormulaError.number);
}

bool toLogical(CellValue value) {
  if (value is BooleanValue) return value.value;
  if (value is! TextValue) return toNumber(value) != 0;
  return switch (value.value.toUpperCase()) {
    'TRUE' => true,
    'FALSE' => false,
    _ => throw const FormulaFailure(FormulaError.value),
  };
}

DateValue toDate(CellValue value) {
  if (value is DateValue) return value;
  if (value is TextValue) {
    if (DateValue.tryParse(value.value) case final date?) return date;
  }
  return DateValue.fromSerial(toNumber(value)) ?? (throw const FormulaFailure(FormulaError.number));
}

/// Compares two values of one kind: two numbers or dates, two texts without
/// case, two booleans or two blanks. Null when the kinds differ.
int? compareSameKind(CellValue a, CellValue b, WorkMeter meter) {
  meter.charge();
  final x = numericOf(a);
  final y = numericOf(b);
  if (x != null && y != null) return x.compareTo(y);
  if (a is TextValue && b is TextValue) {
    if (a.value == b.value) return 0;
    meter.charge(math.min(a.value.length, b.value.length));
    return foldText(a.value).compareTo(foldText(b.value));
  }
  if (a is BooleanValue && b is BooleanValue) return (a.value ? 1 : 0) - (b.value ? 1 : 0);
  return a is BlankValue && b is BlankValue ? 0 : null;
}
