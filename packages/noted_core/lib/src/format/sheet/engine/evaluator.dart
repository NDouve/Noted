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
import 'walk.dart';

/// Thrown where an error value ends a formula or an argument, and caught at
/// the call that handles it or at the formula itself.
final class FormulaFailure implements Exception {
  const FormulaFailure(this.error);

  final FormulaError error;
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

  void add(CellValue value) {
    filled++;
    if (value is! TextValue || value.value.isNotEmpty) visible++;
    if (value is ErrorValue) firstError ??= value.error;
    final number = numericOf(value);
    if (number == null) return;
    count++;
    sum += number;
    least = math.min(least, number);
    greatest = math.max(greatest, number);
  }
}

/// What throwing and catching a failure costs. Like the other units above one,
/// it keeps a unit under about 300 ns whatever the formula, so a calculation at
/// the work limit ends in seconds.
const int _failureWork = 60;

/// What setting up an evaluation or a visit costs.
const int _setUpWork = 10;

/// How far a run of operators has come.
final class _ChainProgress {
  CellValue? left;
  int next = 0;

  /// Whether [left] is converted for the next operator.
  bool ready = false;
}

/// How far a function call has come.
final class _CallProgress {
  /// What each finished operation of the function gave: a value or a
  /// [FormulaFailure].
  final List<Object?> log = [];

  /// The operation a repeated run of the function has reached.
  int at = 0;

  /// The walk of the operation under way.
  RangeWalk? walk;

  /// The result, once there is one of the two.
  CellValue? value;
  FormulaFailure? failure;
}

/// Evaluates the formulas of one calculation. Every formula a formula reads
/// has its result before it.
///
/// A formula that pauses keeps the progress of its operators and calls. Going
/// on takes the path back to where it was and reads finished parts from there;
/// that neither repeats nor counts their work.
final class Evaluator {
  Evaluator({
    required this.source,
    required this.sheets,
    required this.now,
    required this.meter,
    required this.resultAt,
    required this.filledRows,
  });

  final SheetSource source;

  /// Each sheet's position by its folded name.
  final Map<String, int> sheets;

  /// The clock of this calculation; null when it is outside the date range.
  final DateValue? now;
  final WorkMeter meter;

  /// The result of the formula in the cell with this key.
  final CellValue Function(int key) resultAt;

  /// The most rows with a cell on a sheet.
  final int Function(int sheet) filledRows;

  final Map<CellRange, RangeSummary> _summaries = {};

  /// The progress of the formula being evaluated, by node.
  final Map<ChainNode, _ChainProgress> _chains = Map.identity();
  final Map<FormulaCall, _CallProgress> _calls = Map.identity();

  int _sheet = 0;

  /// The value of a formula in a cell of [sheet]. It may throw
  /// [EvaluationPaused]; the same call then goes on.
  CellValue evaluate(Formula formula, int sheet) {
    _sheet = sheet;
    CellValue value;
    try {
      final root = formula.root;
      value = root == null ? const ErrorValue(FormulaError.parse) : orZero(scalar(root));
      meter.charge(_setUpWork);
      if (value is TextValue) value = textResult(value.value);
    } on FormulaFailure catch (failure) {
      value = ErrorValue(failure.error);
    }
    _chains.clear();
    _calls.clear();
    return value;
  }

  /// Forgets the progress of a formula that won't go on.
  void drop() {
    _chains.clear();
    _calls.clear();
  }

  /// The single value of [node]; an error value is thrown.
  ///
  /// Work is counted after an operand has its value, so a pause inside it
  /// doesn't count it twice.
  CellValue scalar(FormulaNode node) {
    final CellValue value;
    switch (node) {
      case ChainNode():
        value = _chain(node);
      case FormulaCall():
        value = _call(node);
      case SignNode():
        final operand = scalar(node.operand);
        meter.charge();
        if (!node.numeric) return operand;
        final number = toNumber(operand);
        value = NumberValue(node.negative ? -number : number);
      case PercentNode():
        var number = toNumber(scalar(node.operand));
        meter.charge(node.count);
        for (var i = 0; i < node.count; i++) {
          number /= 100;
        }
        value = NumberValue(number);
      case LiteralNode():
        meter.charge();
        value = node.value;
      case EmptyNode():
        meter.charge();
        value = const BlankValue();
      case FormulaReference():
        final range = rangeOf(node);
        if (range.cells != 1) throw const FormulaFailure(FormulaError.value);
        value = valueAt(range.sheet, range.top, range.left);
    }
    if (value is ErrorValue) throw FormulaFailure(value.error);
    return value;
  }

  /// Applies the operators from left to right. An operand is converted before
  /// the next one is evaluated, so the leftmost error is the result.
  CellValue _chain(ChainNode node) {
    final progress = _chains[node] ??= _ChainProgress();
    progress.left ??= scalar(node.first);
    while (progress.next < node.rest.length) {
      final (:operator, :operand) = node.rest[progress.next];
      if (!progress.ready) {
        if (operator.isNumeric) progress.left = NumberValue(toNumber(progress.left!));
        progress.ready = true;
      }
      final result = _binary(operator, progress.left!, scalar(operand));
      if (result is ErrorValue) throw FormulaFailure(result.error);
      progress
        ..left = result
        ..next += 1
        ..ready = false;
      meter
        ..charge()
        ..pause();
    }
    return progress.left!;
  }

  CellValue _binary(BinaryOperator operator, CellValue left, CellValue right) {
    switch (operator) {
      case BinaryOperator.power:
        meter.charge(4);
        return power(toNumber(left), toNumber(right));
      case BinaryOperator.multiply:
        return CellValue.number(toNumber(left) * toNumber(right));
      case BinaryOperator.divide:
        final divisor = toNumber(right);
        return divisor == 0
            ? const ErrorValue(FormulaError.divisionByZero)
            : CellValue.number(toNumber(left) / divisor);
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
    final a = left is BlankValue ? _zeroOf(right) : left;
    final b = right is BlankValue ? _zeroOf(left) : right;
    return ComparisonKey(a, meter).compareTo(b, meter) ?? _rank(a) - _rank(b);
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
    final count = call.arguments.length;
    if (count < function.least || count > function.most) throw const FormulaFailure(FormulaError.value);
    final progress = _calls[call] ??= _CallProgress();
    if (progress.value == null && progress.failure == null) {
      progress.at = 0;
      try {
        progress.value = function.evaluate(Arguments._(this, call.arguments, progress));
        meter.charge();
      } on FormulaFailure catch (failure) {
        progress.failure = failure;
        meter.charge(_failureWork);
      }
      meter.pause();
    }
    if (progress.failure case final failure?) throw failure;
    return progress.value!;
  }

  /// The cells [reference] names; `#REF!` when its sheet doesn't exist.
  CellRange rangeOf(FormulaReference reference) {
    final name = reference.sheet;
    if (name == null) return reference.range(_sheet);
    meter.charge(name.length);
    final sheet = sheets[foldText(name)];
    return sheet == null ? throw const FormulaFailure(FormulaError.reference) : reference.range(sheet);
  }

  RangeWalk _walk(CellRange range) {
    meter.charge(_setUpWork);
    return RangeWalk(range, rowCount: source.rowCount(range.sheet), filledRows: filledRows(range.sheet));
  }

  CellValue valueAt(int sheet, int row, int column) {
    meter.charge();
    return read(sheet, row, column);
  }

  /// [valueAt], for a caller that counts the visit itself.
  CellValue read(int sheet, int row, int column) => valueOf(source.cellAt(sheet, row, column), sheet, row, column);

  /// The value of a cell with [content].
  CellValue valueOf(CellContent? content, int sheet, int row, int column) => switch (content) {
    null => const BlankValue(),
    FormulaContent() => resultAt(cellKey(sheet, row, column)),
    NumberValue(:final value) when !value.isFinite => const ErrorValue(FormulaError.number),
    final CellValue value => value,
  };

  double toNumber(CellValue value) {
    final number = switch (value) {
      NumberValue(:final value) => value,
      DateValue(:final serial) => serial,
      BlankValue() => 0.0,
      BooleanValue(:final value) => value ? 1.0 : 0.0,
      TextValue(:final value) => _parse(value) ?? (throw const FormulaFailure(FormulaError.value)),
      ErrorValue(:final error) => throw FormulaFailure(error),
    };
    return number.isFinite ? number : throw const FormulaFailure(FormulaError.number);
  }

  double? _parse(String text) {
    meter.charge(text.length);
    return parseDecimal(text);
  }

  bool toLogical(CellValue value) {
    if (value is BooleanValue) return value.value;
    if (value is! TextValue) return toNumber(value) != 0;
    return booleanOf(value.value) ?? (throw const FormulaFailure(FormulaError.value));
  }

  DateValue toDate(CellValue value) {
    if (value is DateValue) return value;
    if (value is TextValue) {
      if (DateValue.tryParse(value.value) case final date?) return date;
    }
    return DateValue.fromSerial(toNumber(value)) ?? (throw const FormulaFailure(FormulaError.number));
  }
}

/// The arguments of a call, and the only way its function does work.
///
/// Each method here is one operation, kept when it is finished. When a call
/// pauses and goes on, its function runs again from the top and gets the
/// finished operations' results at once, in the same order. So a function must
/// do its work through these methods, and keep what a [visit] or a [once]
/// changes in an object from [keep].
final class Arguments {
  const Arguments._(this.evaluator, this.nodes, this._progress);

  final Evaluator evaluator;
  final List<FormulaNode> nodes;
  final _CallProgress _progress;

  WorkMeter get meter => evaluator.meter;

  int get length => nodes.length;

  /// Whether the argument is there and not left empty.
  bool has(int i) => i < nodes.length && nodes[i] is! EmptyNode;

  /// Does [work], once however often the call goes on. If [work] pauses, it
  /// runs again and has to go on by itself.
  T once<T>(T Function() work) {
    final progress = _progress;
    if (progress.at < progress.log.length) {
      final finished = progress.log[progress.at++];
      return finished is FormulaFailure ? throw finished : finished as T;
    }
    Object? outcome;
    try {
      outcome = work();
    } on FormulaFailure catch (failure) {
      meter.charge(_failureWork);
      outcome = failure;
    }
    progress.log.add(outcome);
    progress
      ..at += 1
      ..walk = null;
    meter.pause();
    return outcome is FormulaFailure ? throw outcome : outcome as T;
  }

  /// An object that stays with the call.
  T keep<T>(T Function() create) => once(create);

  CellValue scalar(int i) => once(() => evaluator.scalar(nodes[i]));

  double number(int i) => once(() => evaluator.toNumber(evaluator.scalar(nodes[i])));

  /// A number without its fraction, kept in the range an int holds exactly on
  /// every platform.
  int integer(int i) => number(i).clamp(-9e15, 9e15).truncate();

  bool logical(int i) => once(() => evaluator.toLogical(evaluator.scalar(nodes[i])));

  /// The argument as text, for a function that goes over it [passes] times.
  String text(int i, {int passes = 1}) => once(() {
    final text = evaluator.scalar(nodes[i]).text;
    meter.charge(text.length * passes);
    return text;
  });

  DateValue date(int i) => once(() => evaluator.toDate(evaluator.scalar(nodes[i])));

  /// The value of a chosen argument: a blank is 0.
  CellValue chosen(int i) => orZero(scalar(i));

  bool isReference(int i) => nodes[i] is FormulaReference;

  /// The cells of an argument that must be a reference: `#VALUE!` for any
  /// other expression, and the error of a reference that is gone.
  CellRange range(int i) => once(
    () => switch (nodes[i]) {
      final FormulaReference reference => evaluator.rangeOf(reference),
      LiteralNode(value: ErrorValue(:final error)) => throw FormulaFailure(error),
      _ => throw const FormulaFailure(FormulaError.value),
    },
  );

  /// [range] before its turn, to check shapes before anything is evaluated:
  /// null for a reference that is gone, whose error waits for its turn.
  CellRange? shape(int i) {
    if (!isReference(i)) {
      if (nodes[i] case LiteralNode(value: ErrorValue())) return null;
      throw const FormulaFailure(FormulaError.value);
    }
    try {
      return range(i);
    } on FormulaFailure {
      return null;
    }
  }

  CellValue valueAt(int sheet, int row, int column) => once(() => evaluator.valueAt(sheet, row, column));

  /// Visits the cells of [range] that aren't blank, row by row, until [visit]
  /// gives false. A [visit] that pauses gets the same cell again.
  void visit(CellRange range, bool Function(int row, int column, CellValue value) visit) => once(() {
    final walk = _progress.walk ??= evaluator._walk(range);
    final ended = walk.advance(evaluator.source, meter, (row, column, content) {
      final value = evaluator.valueOf(content, range.sheet, row, column);
      return value is BlankValue || visit(row, column, value);
    });
    if (!ended) throw const EvaluationPaused();
  });

  RangeSummary summary(CellRange range) {
    final known = once(() {
      meter.charge();
      return evaluator._summaries[range];
    });
    if (known != null) return known;
    final summary = keep(RangeSummary.new);
    visit(range, (row, column, value) {
      summary.add(value);
      return true;
    });
    if (range.cells > 1) once(() => evaluator._summaries[range] = summary);
    return summary;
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

/// `TRUE` or `FALSE` in any case; null for any other text.
bool? booleanOf(String text) => switch (text.length) {
  4 when text.toUpperCase() == 'TRUE' => true,
  5 when text.toUpperCase() == 'FALSE' => false,
  _ => null,
};

/// A value to compare with others of its kind: numbers and dates, texts
/// without case, booleans or blanks. A text is folded once, here.
final class ComparisonKey {
  ComparisonKey(this.value, WorkMeter meter)
    : _text = value is TextValue ? FoldedText(value.value, meter) : null,
      _number = numericOf(value);

  final CellValue value;
  final FoldedText? _text;
  final double? _number;

  /// Orders this value and [other]; null when their kinds differ.
  int? compareTo(CellValue other, WorkMeter meter) {
    meter.charge();
    if (_number case final number?) {
      final otherNumber = numericOf(other);
      return otherNumber == null ? null : number.compareTo(otherNumber);
    }
    return switch ((value, other)) {
      (TextValue(), TextValue(value: final text)) => _text!.compareTo(text, meter),
      (BooleanValue(value: final a), BooleanValue(value: final b)) => (a ? 1 : 0) - (b ? 1 : 0),
      (BlankValue(), BlankValue()) => 0,
      _ => null,
    };
  }

  bool equals(CellValue other, WorkMeter meter) {
    if (_text != null && other is TextValue) {
      meter.charge();
      return _text.equals(other.value, meter);
    }
    return compareTo(other, meter) == 0;
  }
}
