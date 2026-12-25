// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';

import 'package:noted_box_sheet/sheet_model.dart';

/// Sheets in memory, which count how often the engine reads them.
final class TestSheets implements SheetSource {
  TestSheets(Map<String, Map<String, Object?>> sheets) {
    for (final MapEntry(key: name, value: cells) in sheets.entries) {
      names.add(name);
      _rows.add(SplayTreeMap());
      cells.forEach((cell, value) => set('$name!$cell', value));
    }
  }

  /// One sheet, `Main`.
  TestSheets.main(Map<String, Object?> cells) : this({'Main': cells});

  final List<String> names = [];
  final List<SplayTreeMap<int, SplayTreeMap<int, CellContent>>> _rows = [];

  /// Populated cells handed to a visitor.
  int visits = 0;

  /// Single cells read.
  int reads = 0;

  /// Called at each visit.
  void Function()? onVisit;

  /// Sets a cell of a sheet (`Main!A1`, or `A1` on the first): a number, a
  /// boolean, a text, a formula (a text with `=` first), a [CellContent], or
  /// null for an explicit blank.
  void set(String address, Object? value) => setAt(at(address), value);

  void setAt(CellAddress cell, Object? value) =>
      (_rows[cell.sheet][cell.row] ??= SplayTreeMap())[cell.column] = contentOf(value);

  void remove(CellAddress cell) {
    final row = _rows[cell.sheet][cell.row];
    row?.remove(cell.column);
    if (row != null && row.isEmpty) _rows[cell.sheet].remove(cell.row);
  }

  CellAddress at(String address) {
    final bang = address.lastIndexOf('!');
    final sheet = bang < 0 ? 0 : names.indexOf(address.substring(0, bang));
    final reference = Formula.parse('=${address.substring(bang + 1)}').references.single;
    return CellAddress(sheet, reference.first.row!, reference.first.column);
  }

  static CellContent contentOf(Object? value) => switch (value) {
    final CellContent content => content,
    null => const BlankValue(),
    final num number => NumberValue(number.toDouble()),
    final bool flag => BooleanValue(flag),
    final String text => text.startsWith('=') ? FormulaContent(text) : TextValue(text),
    _ => throw ArgumentError.value(value),
  };

  @override
  int get sheetCount => names.length;

  @override
  String sheetName(int sheet) => names[sheet];

  @override
  int rowCount(int sheet) => (_rows[sheet].lastKey() ?? -1) + 1;

  @override
  CellContent? cellAt(int sheet, int row, int column) {
    reads++;
    return _rows[sheet][row]?[column];
  }

  @override
  void visitCells(
    int sheet, {
    required int top,
    required int left,
    required int bottom,
    required int right,
    required CellVisitor visit,
  }) {
    final rows = _rows[sheet];
    for (var row = rows.firstKeyAfter(top - 1); row != null && row <= bottom; row = rows.firstKeyAfter(row)) {
      final cells = rows[row]!;
      for (var column = cells.firstKeyAfter(left - 1); column != null; column = cells.firstKeyAfter(column)) {
        if (column > right) break;
        visits++;
        onVisit?.call();
        if (!visit(row, column, cells[column]!)) return;
      }
    }
  }
}

DateTime testClock() => DateTime(2024, 2, 29, 12);

SheetCalculation calculate(TestSheets sheets, {FormulaLimits limits = const FormulaLimits()}) =>
    SheetCalculation(sheets, clock: testClock, limits: limits)..run();

/// Every result of a full calculation, by address (`0!A1`).
Map<String, CellValue> resultsOf(CalculationResult result) => {
  for (final (cell, value) in result.entries) '$cell': value,
};

/// The value of [formula] in `Main!Z99` over [cells].
CellValue valueOf(String formula, [Map<String, Object?> cells = const {}]) {
  final sheets = TestSheets.main({...cells, 'Z99': FormulaContent(formula)});
  return calculate(sheets).result!.valueAt(0, 98, 25)!;
}

/// [valueOf] as a plain value: a number, a text, a boolean, or the text of a
/// date or an error.
Object plain(String formula, [Map<String, Object?> cells = const {}]) => switch (valueOf(formula, cells)) {
  NumberValue(:final value) => value,
  TextValue(:final value) => value,
  BooleanValue(:final value) => value,
  final value => value.text,
};
