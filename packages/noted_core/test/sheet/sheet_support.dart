// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/sheet.dart';

/// A stored sheet; its id is its name with `id-` before it.
Map<String, Object?> sheetOf(String name, List<Object?> rows, {bool header = false}) => {
  'id': 'id-$name',
  'name': name,
  if (header) 'header': true,
  'rows': rows,
};

/// A stored Sheet box.
Map<String, Object?> boxOf(List<Object?> sheets, {List<Object?> styles = const []}) => {
  'v': 1,
  if (styles.isNotEmpty) 'styles': styles,
  'sheets': sheets,
};

/// A stored box of the one sheet `Main`.
Map<String, Object?> mainOf(List<Object?> rows, {List<Object?> styles = const [], bool header = false}) =>
    boxOf([sheetOf('Main', rows, header: header)], styles: styles);

Map<String, Object?> formula(String source, {Object? cached}) => {'f': source, 'c': ?cached};

DateTime testClock() => DateTime(2024, 2, 29, 12);

/// The formulas in [cells] that one [CellEvaluator] with [budget] works out, in
/// that order, and those it gives up. A cell without a formula is in neither.
({Map<CellAddress, CellValue> results, List<CellAddress> unfinished}) evaluateCells(
  SheetSource source,
  Iterable<CellAddress> cells, {
  required DateTime Function() clock,
  required WorkBudget budget,
}) {
  final evaluator = CellEvaluator(source, clock: clock, budget: budget);
  final results = <CellAddress, CellValue>{};
  final unfinished = <CellAddress>[];
  for (final cell in cells) {
    if (source.cellAt(cell.sheet, cell.row, cell.column) is! FormulaContent) continue;
    if (evaluator.valueOf(cell) case final value?) {
      results[cell] = value;
    } else {
      unfinished.add(cell);
    }
  }
  return (results: results, unfinished: unfinished);
}

String textOf(Object? json, {String? range, WorkBudget? budget, String Function(String)? filter}) {
  final answer = sheetAiText(json, range: range, budget: budget, clock: testClock, filter: filter)!;
  if (answer.isError) throw StateError(answer.text);
  return answer.text;
}

/// The lines of [textOf] inside its fence.
List<String> linesOf(Object? json, {String? range, WorkBudget? budget, String Function(String)? filter}) {
  final lines = textOf(json, range: range, budget: budget, filter: filter).split('\n');
  if (lines.first != lines.last || !RegExp(r'^`{3,}$').hasMatch(lines.first)) throw StateError('No fence.');
  return lines.sublist(1, lines.length - 1);
}

/// The ranges of the "Not shown" lines.
List<String> restOf(List<String> lines) => [
  for (final line in lines)
    if (RegExp(r'^Not shown: (.*?)(?: \(\d+ sheets\))?$').firstMatch(line) case final match?) match[1]!,
];
