// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../engine/address.dart';
import '../engine/calculation.dart';
import '../engine/limits.dart';
import '../engine/value.dart';
import 'cell_text.dart';
import 'json_value.dart';
import 'sheet_data.dart';

/// The part of a sheet the snapshot shows, from A1.
const int snapshotRows = 60;
const int snapshotColumns = 20;

/// The most characters of one cell in the snapshot.
const int snapshotCellLength = 200;

/// The most UTF-8 bytes of the snapshot.
const int snapshotBytes = 16 * 1024;

final Expando<CalculationResult> _results = Expando();

/// Keeps [results] with the [data] they were calculated from, so its snapshot
/// takes them instead of calculating its window.
void keepResults(SheetData data, CalculationResult results) => _results[data] = results;

/// The results kept with [data], or null.
CalculationResult? resultsOf(SheetData data) => _results[data];

/// The text snapshot of [data] (0035): each sheet's name when there are
/// several, then its first rows as shown, tab between cells.
///
/// Apart from the ranges its formulas read, it costs the same whatever the
/// size of the sheets. A formula over the work limit shows `…`.
String sheetSnapshot(SheetData data, {DateTime Function() clock = DateTime.now, int work = FormulaLimits.windowWork}) {
  final results = resultsOf(data);
  final formulas = [
    for (var sheet = 0; sheet < data.sheets.length; sheet++) results == null ? _formulas(data, sheet) : <CellAddress>[],
  ];
  // The sheets share the work, so many heavy ones cost no more than one.
  final calculated = formulas.where((cells) => cells.isNotEmpty).length;
  final lines = _Lines();
  for (var sheet = 0; sheet < data.sheets.length; sheet++) {
    final shown = ShownValues(
      data,
      results ??
          (formulas[sheet].isEmpty
              ? null
              : evaluateWindow(data, formulas[sheet], clock: clock, work: work ~/ calculated)),
    );
    if (data.sheets.length > 1) {
      if (sheet > 0) lines.add('');
      if (!lines.add(data.sheets[sheet].name)) return lines.cut('… more sheets');
    }
    final used = data.sheets[sheet];
    final rows = used.usedRows < snapshotRows ? used.usedRows : snapshotRows;
    for (var row = 0; row < rows; row++) {
      if (!lines.add(_line(shown, sheet, row))) return lines.cut('… more rows');
    }
    if (used.usedRows > rows && !lines.add('… more rows')) return lines.cut('… more rows');
    if (used.usedColumns > snapshotColumns && !lines.add('… more columns')) return lines.cut('… more columns');
  }
  return lines.text;
}

List<CellAddress> _formulas(SheetData data, int sheet) {
  final cells = <CellAddress>[];
  data.visitCells(
    sheet,
    top: 0,
    left: 0,
    bottom: snapshotRows - 1,
    right: snapshotColumns - 1,
    visit: (row, column, content) {
      if (content is FormulaContent) cells.add(CellAddress(sheet, row, column));
      return true;
    },
  );
  return cells;
}

String _line(ShownValues shown, int sheet, int row) {
  final cells = shown.data.sheets[sheet].rowAt(row);
  final line = StringBuffer();
  if (cells == null) return '';
  var column = 0;
  for (var i = 0; i < cells.length && cells.columnAt(i) < snapshotColumns; i++) {
    final text = shown.textOf(cells.cells[i], sheet, row, cells.columnAt(i));
    if (text.isEmpty) continue;
    line.write('\t' * (cells.columnAt(i) - column));
    column = cells.columnAt(i);
    final cut = cutText(text, snapshotCellLength);
    // A cell stays on its line and in its column.
    line.write(cut.replaceAll(RegExp(r'[\t\r\n]+'), ' '));
    if (cut.length < text.length) line.write('…');
  }
  return line.toString();
}

/// Lines within [snapshotBytes], with room for a last one that says what was
/// cut.
final class _Lines {
  static const int _room = 32;

  final StringBuffer _text = StringBuffer();
  int _bytes = 0;
  bool _any = false;

  String get text => _text.toString();

  bool add(String line) {
    final bytes = utf8Bytes(line) + 1;
    if (_bytes + bytes > snapshotBytes - _room) return false;
    _write(line);
    _bytes += bytes;
    return true;
  }

  String cut(String mark) {
    _write(mark);
    return text;
  }

  void _write(String line) {
    if (_any) _text.write('\n');
    _any = true;
    _text.write(line);
  }
}
