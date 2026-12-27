// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'address.dart';
import 'evaluator.dart';
import 'formula.dart';
import 'limits.dart';
import 'source.dart';
import 'text.dart';
import 'value.dart';
import 'walk.dart';

enum CalculationStatus {
  running,

  /// Finished: the result is there.
  done,

  /// Stopped by [SheetCalculation.cancel], or by an error its source threw.
  cancelled,

  /// Stopped by a limit of [FormulaLimits].
  overLimit,
}

/// The results of every formula of one calculation. It never changes.
final class CalculationResult {
  CalculationResult._(this._values, this._unsteady);

  final Map<int, CellValue> _values;
  final Set<int> _unsteady;

  /// Whether the formula in a cell is a [Formula.isUnsteady] one, or reads one
  /// directly or through other cells.
  bool isUnsteady(int sheet, int row, int column) => _unsteady.contains(cellKey(sheet, row, column));

  /// How many formulas it has a result for.
  int get length => _values.length;

  /// The result of the formula in a cell; null if there was none.
  CellValue? valueAt(int sheet, int row, int column) => _values[cellKey(sheet, row, column)];

  /// Every formula cell with its result.
  Iterable<(CellAddress, CellValue)> get entries =>
      _values.entries.map((entry) => (CellAddress.ofKey(entry.key), entry.value));
}

/// One calculation of a box's formulas, run in slices.
///
/// Call [step] until it no longer gives [CalculationStatus.running]. Only then
/// is there a [result], and only when it is done: a cancelled or over-limit
/// calculation publishes nothing.
final class SheetCalculation {
  /// Calculates every formula of [source].
  SheetCalculation(
    SheetSource source, {
    required DateTime Function() clock,
    FormulaLimits limits = const FormulaLimits(),
  }) : this._(source, clock, limits, null, const {});

  /// Calculates only what [changed] reaches, and the formulas that read the
  /// clock; the other results come from [previous].
  ///
  /// [changed] names every cell whose content differs from the one [previous]
  /// was made of. The sheets and the places of their cells must be the same:
  /// after a sheet, row or column edit, calculate everything.
  SheetCalculation.changed(
    SheetSource source, {
    required CalculationResult previous,
    required Iterable<CellAddress> changed,
    required DateTime Function() clock,
    FormulaLimits limits = const FormulaLimits(),
  }) : this._(source, clock, limits, previous, {for (final cell in changed) cell.key});

  SheetCalculation._(
    SheetSource source,
    DateTime Function() clock,
    FormulaLimits limits,
    CalculationResult? previous,
    Set<int> changed,
  ) : _meter = WorkMeter(limits.work),
      _limits = limits {
    _graph = _Graph(source, _meter, clock, previous, changed);
    _phases = _run().iterator;
  }

  final WorkMeter _meter;
  final FormulaLimits _limits;
  late final _Graph _graph;
  late final Iterator<void> _phases;

  CalculationStatus _status = CalculationStatus.running;
  CalculationResult? _result;

  CalculationStatus get status => _status;

  /// The results; null until the calculation is done.
  CalculationResult? get result => _result;

  /// The work units used so far.
  int get work => _meter.work;

  /// How many formulas were evaluated, not taken from an earlier result.
  int get evaluated => _graph.evaluated;

  /// Runs until [budget] work units are used, or a little more: between two
  /// pauses it does the work on one cell or one text at most, or on one
  /// formula's source. That passes the budget by less than [stepOverrun].
  ///
  /// Slicing doesn't change [work] or where a limit ends the calculation.
  CalculationStatus step(int budget) {
    if (_status != CalculationStatus.running) return _status;
    _meter.sliceEnd = _meter.work + math.max(1, budget);
    return _advance();
  }

  /// The most units a [step] can use past its budget.
  static const int stepOverrun = 8 * FormulaLimits.textLength;

  /// Runs to the end without a pause.
  CalculationStatus run() {
    if (_status != CalculationStatus.running) return _status;
    _meter.sliceEnd = null;
    return _advance();
  }

  /// Stops the calculation for good. It does nothing once it has ended.
  void cancel() {
    if (_status == CalculationStatus.running) _status = CalculationStatus.cancelled;
  }

  CalculationStatus _advance() {
    var finished = false;
    try {
      finished = !_phases.moveNext();
    } on WorkLimitExceeded {
      if (_status == CalculationStatus.running) _status = CalculationStatus.overLimit;
    } catch (_) {
      cancel();
      rethrow;
    }
    if (finished && _status == CalculationStatus.running) {
      _result = CalculationResult._(_graph.values, _graph.unsteady);
      _status = CalculationStatus.done;
    }
    return _status;
  }

  Iterable<void> _run() sync* {
    for (final _ in _graph.scan(_limits)) {
      yield null;
    }
    for (final node in _graph.formulas) {
      for (final _ in _graph.settle(node)) {
        yield null;
      }
    }
  }
}

/// Calculates only the formulas in [cells] and what they read, in one go. For
/// a cell without a formula the result has nothing.
///
/// Null when it would take more than [work] units. Apart from the ranges the
/// formulas read, the cost doesn't depend on the size of the sheets.
CalculationResult? evaluateWindow(
  SheetSource source,
  Iterable<CellAddress> cells, {
  required DateTime Function() clock,
  int work = FormulaLimits.windowWork,
}) {
  final meter = WorkMeter(work);
  final graph = _Graph(source, meter, clock, null, const {});
  try {
    final roots = <_FormulaNode>[];
    for (final cell in cells) {
      meter.charge();
      if (graph.formulaAt(cell.sheet, cell.row, cell.column) case final node?) roots.add(node);
    }
    for (final root in roots) {
      // Nothing pauses without a slice, so this runs to the end.
      graph.settle(root).forEach((_) {});
    }
    return CalculationResult._({for (final root in roots) root.key: root.value!}, graph.unsteady);
  } on WorkLimitExceeded {
    return null;
  }
}

/// Works out single formulas and what they read, as they are asked for, within
/// a [WorkBudget].
///
/// A formula that needs more than its share is given up, and so is one that
/// reads it; the others go on, and what is worked out is kept for them.
final class CellEvaluator {
  CellEvaluator(SheetSource source, {required DateTime Function() clock, required this.budget})
    : _graph = _Graph(source, WorkMeter(0), clock, null, const {});

  final WorkBudget budget;
  final _Graph _graph;

  /// The result of the formula in [cell]; null when it was given up, and for a
  /// cell without a formula.
  CellValue? valueOf(CellAddress cell) {
    final node = _graph.formulaAt(cell.sheet, cell.row, cell.column);
    if (node == null) return null;
    if (node.value case final value?) return value;
    final meter = _graph._meter;
    final before = meter.work, share = budget.share;
    if (share == 0) return null;
    meter.limit = before + share;
    try {
      meter.charge();
      // Nothing pauses without a slice, so this runs to the end.
      _graph.settle(node).forEach((_) {});
      return node.value;
    } on WorkLimitExceeded {
      // What took most of the share by itself is heavy for the next one too.
      _graph.giveUp(node, (part) => meter.work - part.startWork > share ~/ 2);
      budget.givenUp++;
      return null;
    } on _ReadsGivenUp {
      _graph.giveUp(node, (_) => true);
      return null;
    } finally {
      budget.used += meter.work - before;
    }
  }
}

/// Calculates only the formulas in [cells] and what they read, within what
/// [budget] has left, and takes the work from it.
///
/// Unlike [evaluateWindow] it gives the results it has: [unfinished] names the
/// formulas that were given up (see [CellEvaluator]). A cell without a formula
/// is in neither. It doesn't find out which results are
/// [CalculationResult.isUnsteady].
({CalculationResult results, List<CellAddress> unfinished}) evaluateCells(
  SheetSource source,
  Iterable<CellAddress> cells, {
  required DateTime Function() clock,
  required WorkBudget budget,
}) {
  final evaluator = CellEvaluator(source, clock: clock, budget: budget);
  final values = <int, CellValue>{};
  final unfinished = <CellAddress>[];
  for (final cell in cells) {
    if (source.cellAt(cell.sheet, cell.row, cell.column) is! FormulaContent) continue;
    final value = evaluator.valueOf(cell);
    if (value == null) {
      unfinished.add(cell);
    } else {
      values[cell.key] = value;
    }
  }
  return (results: CalculationResult._(values, const {}), unfinished: unfinished);
}

/// Thrown where a formula reads one that was given up.
final class _ReadsGivenUp implements Exception {
  const _ReadsGivenUp();
}

/// A formula, or a rectangle formulas read.
sealed class _Node {
  /// The order of discovery, and the earliest node of its cycle; -1 before.
  int order = -1;
  int low = -1;

  /// Whether it waits for the rest of its cycle.
  bool waiting = false;

  /// Whether it is in a cycle or reads one, a branch never taken included.
  bool cyclic = false;

  /// Whether something it reads changed.
  bool dirty = false;

  /// Whether it is or reads a [Formula.isUnsteady] one.
  bool unsteady = false;

  void inherit(_Node dependency) {
    cyclic |= dependency.cyclic;
    dirty |= dependency.dirty;
    unsteady |= dependency.unsteady;
  }
}

final class _FormulaNode extends _Node {
  _FormulaNode(this.key, this.content);

  final int key;
  final FormulaContent content;
  late final Formula formula;

  /// The work done before it.
  int startWork = 0;
  final List<_Node> dependencies = [];
  int next = 0;
  CellValue? value;
}

/// What a rectangle costs beside the edges of the formulas in it.
const int _rangeWork = 30;

/// Shared by every formula that reads the same rectangle, so the edges are
/// formula to rectangle and rectangle to the formulas inside.
final class _RangeNode extends _Node {
  _RangeNode(this.range);

  final CellRange range;

  /// The formulas inside, for a window; null when the column index has them.
  List<_FormulaNode>? members;
  int column = 0;
  int next = 0;
  bool started = false;
}

/// Lists of formulas or cells by column, each in row order.
final class _ColumnIndex<T> {
  _ColumnIndex(this._rowOf);

  final int Function(T entry) _rowOf;

  /// The filled columns by the [cellKey] of their first cell, each with its
  /// place among all columns.
  final Map<int, (int, List<T>)> _filled = {};
  late final List<(int, List<T>)> _columns = _filled.values.toList()..sort((a, b) => a.$1.compareTo(b.$1));

  static int _placeOf(int sheet, int column) => sheet * maxColumns + column;

  /// Adds an entry below the earlier ones of its column.
  void add(int sheet, int column, T entry) =>
      (_filled[cellKey(sheet, 0, column)] ??= (_placeOf(sheet, column), [])).$2.add(entry);

  int get length => _columns.length;

  /// The place in the filled columns of the first one of [range] or after it.
  int firstColumn(CellRange range) =>
      _firstAtLeast(_columns, _placeOf(range.sheet, range.left), (column) => column.$1);

  /// The entries of the filled column at [place], or null past [range].
  List<T>? columnAt(int place, CellRange range) =>
      place < length && _columns[place].$1 <= _placeOf(range.sheet, range.right) ? _columns[place].$2 : null;

  /// The place in [entries] of the first one in or below the top of [range].
  int firstRow(List<T> entries, CellRange range) => _firstAtLeast(entries, range.top, _rowOf);

  bool touches(CellRange range, WorkMeter meter) {
    for (var place = firstColumn(range); ; place++) {
      final entries = columnAt(place, range);
      if (entries == null) return false;
      meter.charge();
      final first = firstRow(entries, range);
      if (first < entries.length && _rowOf(entries[first]) <= range.bottom) return true;
    }
  }

  static int _firstAtLeast<E>(List<E> sorted, int wanted, int Function(E entry) valueOf) {
    var low = 0;
    var high = sorted.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (valueOf(sorted[middle]) < wanted) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

/// The formulas of a calculation and what they read.
///
/// [settle] walks the dependencies with Tarjan's algorithm on its own stack,
/// so no chain is too long. It finishes each group of nodes after everything
/// the group reads: a group of more than one, or a formula that reads itself,
/// is a cycle, and any other formula is evaluated there and then.
final class _Graph {
  _Graph(this._source, this._meter, DateTime Function() clock, this._previous, this._changed) {
    final now = clock();
    _evaluator = Evaluator(
      source: _source,
      sheets: _sheets = {
        for (var sheet = 0; sheet < _source.sheetCount; sheet++) foldText(_source.sheetName(sheet)): sheet,
      },
      now: DateValue.of(now.year, now.month, now.day, now.hour * 3600 + now.minute * 60 + now.second),
      meter: _meter,
      resultAt: (key) => _nodes[key]!.value!,
      filledRows: (sheet) => _filledRows?[sheet] ?? const FormulaLimits().populatedCells,
    );
    // The index takes each column from the top down.
    for (final cell in _changed.map(CellAddress.ofKey).toList()..sort((a, b) => a.row.compareTo(b.row))) {
      _changedIndex.add(cell.sheet, cell.column, cell.row);
    }
  }

  final SheetSource _source;
  final WorkMeter _meter;
  final CalculationResult? _previous;
  final Set<int> _changed;
  late final Evaluator _evaluator;
  late final Map<String, int> _sheets;

  final Map<int, _FormulaNode> _nodes = {};
  final Map<CellRange, _RangeNode> _ranges = {};
  final _ColumnIndex<int> _changedIndex = _ColumnIndex((row) => row);

  /// The formulas by column, once [scan] has found them all; null in a window,
  /// where they are found as they are read.
  _ColumnIndex<_FormulaNode>? _index;

  /// The rows with a cell on each sheet, once [scan] has counted them; null in
  /// a window, which takes the most there can be.
  List<int>? _filledRows;

  final List<_Node> _path = [];
  final List<_Node> _waiting = [];
  int _discovered = 0;
  int evaluated = 0;

  /// The formulas [giveUp] left without a value, by key.
  final Set<int> _givenUp = {};

  Iterable<_FormulaNode> get formulas => _nodes.values;

  /// The values so far. Each goes in as its formula is finished, so the last
  /// slice has no more to do than the others.
  final Map<int, CellValue> values = {};

  /// The keys of the finished formulas that are unsteady.
  final Set<int> unsteady = {};

  /// Finds every formula, and yields when a slice is spent.
  Iterable<void> scan(FormulaLimits limits) sync* {
    final index = _ColumnIndex<_FormulaNode>((node) => rowOfKey(node.key));
    final filledRows = List.filled(_source.sheetCount, 0);
    var populated = 0;
    for (var sheet = 0; sheet < _source.sheetCount; sheet++) {
      var last = -1;
      bool visit(int row, int column, CellContent content) {
        if (row != last) filledRows[sheet]++;
        last = row;
        if (content is BlankValue) return true;
        if (++populated > limits.populatedCells) throw const WorkLimitExceeded();
        if (content is FormulaContent) {
          if (_nodes.length == limits.formulas) throw const WorkLimitExceeded();
          final key = cellKey(sheet, row, column);
          index.add(sheet, column, _nodes[key] = _FormulaNode(key, content));
        }
        return true;
      }

      // It meets every row with a cell, so no other row is counted.
      final walk = RangeWalk(
        CellRange(sheet, 0, 0, maxRows - 1, maxColumns - 1),
        rowCount: _source.rowCount(sheet),
        filledRows: 0,
      );
      while (!walk.advance(_source, _meter, visit)) {
        yield null;
      }
    }
    _index = index;
    _filledRows = filledRows;
  }

  /// The formula in a cell; null for any other cell.
  _FormulaNode? formulaAt(int sheet, int row, int column) {
    final key = cellKey(sheet, row, column);
    final known = _nodes[key];
    if (known != null || _index != null) return known;
    final content = _source.cellAt(sheet, row, column);
    return content is FormulaContent ? _nodes[key] = _FormulaNode(key, content) : null;
  }

  /// Gives [root] and every formula it reads a value, and yields when a slice
  /// is spent.
  Iterable<void> settle(_FormulaNode root) sync* {
    if (root.order >= 0) return;
    _discover(root);
    while (_path.isNotEmpty) {
      if (_meter.sliceSpent) yield null;
      final node = _path.last;
      final dependency = _nextDependency(node);
      if (dependency != null) {
        _meter.charge();
        if (dependency.order < 0) {
          _discover(dependency);
        } else if (dependency.waiting) {
          if (dependency == node) node.cyclic = true;
          node.low = math.min(node.low, dependency.order);
        } else {
          node.inherit(dependency);
        }
        continue;
      }
      if (node.low == node.order) {
        if (_waiting.last != node) {
          // The node is the first of its cycle: what one reads, all read.
          final first = _waiting.lastIndexOf(node);
          var unsteady = false;
          for (var i = first; i < _waiting.length; i++) {
            unsteady |= _waiting[i].unsteady;
          }
          for (var i = first; i < _waiting.length; i++) {
            _waiting[i]
              ..cyclic = true
              ..unsteady = unsteady;
          }
        }
        while (node.waiting) {
          final member = _waiting.last;
          // A pause leaves the member waiting, to be taken up again.
          while (!_finish(member)) {
            yield null;
          }
          _waiting.removeLast();
          member.waiting = false;
        }
      }
      _path.removeLast();
      if (_path.isEmpty) break;
      final parent = _path.last;
      if (node.waiting) {
        parent.low = math.min(parent.low, node.low);
      } else {
        parent.inherit(node);
      }
    }
  }

  /// Leaves the formula being settled, [root], without a value, and with it
  /// those on the way to where it stopped that [heavy] names. What has no value
  /// yet is taken back, so a later formula can start it again.
  void giveUp(_FormulaNode root, bool Function(_FormulaNode node) heavy) {
    _givenUp.add(root.key);
    for (final node in _path) {
      if (node is _FormulaNode && heavy(node)) _givenUp.add(node.key);
    }
    for (final node in _waiting) {
      switch (node) {
        case _FormulaNode():
          _nodes.remove(node.key);
        case _RangeNode():
          _ranges.remove(node.range);
      }
    }
    _path.clear();
    _waiting.clear();
    _evaluator.drop();
  }

  void _discover(_Node node) {
    if (node is _FormulaNode) {
      if (_givenUp.contains(node.key)) throw const _ReadsGivenUp();
      node.startWork = _meter.work;
    }
    node
      ..order = _discovered
      ..low = _discovered
      ..waiting = true;
    _discovered++;
    _path.add(node);
    _waiting.add(node);
    switch (node) {
      case _FormulaNode():
        _readFormula(node);
      case _RangeNode():
        _meter.charge(_rangeWork);
        node.dirty = _changed.isNotEmpty && _changedIndex.touches(node.range, _meter);
        if (_index == null) _readMembers(node);
    }
  }

  void _readFormula(_FormulaNode node) {
    // Split into tokens, then parsed.
    _meter.charge(node.content.source.length * 2);
    final formula = node.formula = Formula.of(node.content);
    final home = sheetOfKey(node.key);
    node.unsteady = formula.isUnsteady;
    node.dirty =
        formula.isVolatile || _changed.contains(node.key) || !(_previous?._values.containsKey(node.key) ?? false);
    for (final reference in formula.references) {
      _meter.charge();
      final name = reference.sheet;
      final sheet = name == null ? home : _sheets[foldText(name)];
      if (sheet == null) continue;
      final range = reference.range(sheet);
      if (range.cells > 1) {
        node.dependencies.add(_ranges[range] ??= _RangeNode(range));
        continue;
      }
      if (_changed.contains(cellKey(sheet, range.top, range.left))) node.dirty = true;
      if (formulaAt(sheet, range.top, range.left) case final read?) node.dependencies.add(read);
    }
  }

  void _readMembers(_RangeNode node) {
    final sheet = node.range.sheet;
    final members = node.members = [];
    // Nothing pauses in a window.
    RangeWalk(node.range, rowCount: _source.rowCount(sheet), filledRows: const FormulaLimits().populatedCells).advance(
      _source,
      _meter,
      (row, column, content) {
        if (content is FormulaContent) {
          final key = cellKey(sheet, row, column);
          members.add(_nodes[key] ??= _FormulaNode(key, content));
        }
        return true;
      },
    );
  }

  _Node? _nextDependency(_Node node) {
    switch (node) {
      case _FormulaNode():
        return node.next < node.dependencies.length ? node.dependencies[node.next++] : null;
      case _RangeNode(members: final members?):
        return node.next < members.length ? members[node.next++] : null;
      case _RangeNode():
        return _nextMember(node, _index!);
    }
  }

  /// The next formula inside a rectangle, column by column. The index has
  /// them, so a rectangle holds no list of its own.
  _FormulaNode? _nextMember(_RangeNode node, _ColumnIndex<_FormulaNode> index) {
    final range = node.range;
    if (!node.started) {
      node
        ..started = true
        ..column = index.firstColumn(range)
        ..next = -1;
    }
    while (true) {
      final column = index.columnAt(node.column, range);
      if (column == null) return null;
      if (node.next < 0) {
        _meter.charge();
        node.next = index.firstRow(column, range);
      }
      if (node.next < column.length) {
        final member = column[node.next];
        if (rowOfKey(member.key) <= range.bottom) {
          node.next++;
          return member;
        }
      }
      node
        ..column += 1
        ..next = -1;
    }
  }

  /// Gives a formula its value; false when its slice is spent before the end.
  bool _finish(_Node node) {
    if (node is! _FormulaNode) return true;
    if (node.cyclic) {
      node.value = const ErrorValue(FormulaError.cycle);
    } else if (!node.dirty) {
      node.value = _previous!._values[node.key];
    } else {
      try {
        node.value = _evaluator.evaluate(node.formula, sheetOfKey(node.key));
      } on EvaluationPaused {
        return false;
      }
      evaluated++;
    }
    values[node.key] = node.value!;
    if (node.unsteady) unsteady.add(node.key);
    return true;
  }
}
