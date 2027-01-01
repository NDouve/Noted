// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'address.dart';
import 'formula.dart';
import 'text.dart';

/// A change to a box's sheets that formulas follow.
///
/// Every sheet name is the display name before the change.
sealed class ReferenceEdit {
  const ReferenceEdit(this.sheet);

  final String sheet;
}

/// [count] new rows before row [at] (from 0).
final class RowsInserted extends ReferenceEdit {
  const RowsInserted(super.sheet, this.at, this.count);

  final int at;
  final int count;
}

/// [count] rows gone from row [at] (from 0).
final class RowsDeleted extends ReferenceEdit {
  const RowsDeleted(super.sheet, this.at, this.count);

  final int at;
  final int count;
}

/// [count] new columns before column [at] (from 0).
final class ColumnsInserted extends ReferenceEdit {
  const ColumnsInserted(super.sheet, this.at, this.count);

  final int at;
  final int count;
}

/// [count] columns gone from column [at] (from 0).
final class ColumnsDeleted extends ReferenceEdit {
  const ColumnsDeleted(super.sheet, this.at, this.count);

  final int at;
  final int count;
}

/// The sheet's name is now [name].
final class SheetRenamed extends ReferenceEdit {
  const SheetRenamed(super.sheet, this.name);

  final String name;
}

/// The sheet is gone.
final class SheetDeleted extends ReferenceEdit {
  const SheetDeleted(super.sheet);
}

/// The cells of [from] are now at [row] and [column] of the sheet [to], as a cut
/// and a paste move them.
///
/// A reference follows when all its cells moved. One with only a part of them
/// stays, as in Excel.
final class CellsMoved extends ReferenceEdit {
  const CellsMoved(super.sheet, this.from, this.to, this.row, this.column);

  /// The cells on [sheet]; the sheet's position in it isn't read.
  final CellRange from;

  /// The display name of the sheet they are on now.
  final String to;
  final int row;
  final int column;
}

/// [source] with its references following [edit]. [home] is the name of the
/// sheet that holds the formula, and [newHome] of the one it moves to with the
/// edit.
///
/// Only the references change; every other character stays. A reference whose
/// cells are all gone becomes `#REF!`, a range that loses a part shrinks, and
/// a broken formula stays as it is.
String rewriteFormula(String source, ReferenceEdit edit, {required String home, String? newHome}) =>
    _splice(source, _changes(source, edit, home, newHome ?? home));

/// Whether [rewriteFormula] changes [source]. A formula it leaves alone can
/// still get another value, such as a sum over a column that lost a row.
bool editTouchesFormula(String source, ReferenceEdit edit, {required String home}) =>
    _changes(source, edit, home, home).isNotEmpty;

/// [source] as a copy [rows] down and [columns] to the right has it: parts
/// without `$` move, and a reference that leaves the sheet becomes `#REF!`.
String offsetFormula(String source, int rows, int columns) {
  if (rows == 0 && columns == 0) return source;
  final changes = <_Change>[];
  for (final reference in Formula.parse(source).references) {
    ({int column, int? row})? move(ReferencePoint point) {
      final column = point.columnFixed ? point.column : point.column + columns;
      final row = point.row == null || point.rowFixed ? point.row : point.row! + rows;
      if (column < 0 || column >= maxColumns || (row != null && (row < 0 || row >= maxRows))) return null;
      return (column: column, row: row);
    }

    final first = move(reference.first);
    final last = reference.last == null ? first : move(reference.last!);
    if (first == null || last == null) {
      changes.add(_lost(reference));
    } else {
      _movePoint(changes, source, reference.first, first.column, first.row);
      if (reference.last != null) _movePoint(changes, source, reference.last!, last.column, last.row);
    }
  }
  return _splice(source, changes);
}

typedef _Change = ({int start, int end, String text});

_Change _lost(FormulaReference reference) => (start: reference.start, end: reference.end, text: '#REF!');

/// Writes a moved point, keeping its `$`s and, where the column stays, the
/// case of its letters.
void _movePoint(List<_Change> changes, String source, ReferencePoint point, int column, int? row) {
  if (column == point.column && row == point.row) return;
  final letters = column == point.column
      ? RegExp('[A-Za-z]+').firstMatch(source.substring(point.start, point.end))![0]!
      : columnLetters(column);
  final rowText = row == null ? '' : '${point.rowFixed ? r'$' : ''}${row + 1}';
  changes.add((start: point.start, end: point.end, text: '${point.columnFixed ? r'$' : ''}$letters$rowText'));
}

String _splice(String source, List<_Change> changes) {
  if (changes.isEmpty) return source;
  final result = StringBuffer();
  var at = 0;
  for (final change in changes) {
    result
      ..write(source.substring(at, change.start))
      ..write(change.text);
    at = change.end;
  }
  result.write(source.substring(at));
  return result.toString();
}

List<_Change> _changes(String source, ReferenceEdit edit, String home, String newHome) {
  final changes = <_Change>[];
  for (final reference in Formula.parse(source).references) {
    if (!_sameName(reference.sheet ?? home, edit.sheet)) continue;
    switch (edit) {
      case SheetRenamed(:final name):
        if (reference.sheet == null) continue;
        final written = quoteSheetName(name);
        if (written != source.substring(reference.sheetStart, reference.sheetEnd)) {
          changes.add((start: reference.sheetStart, end: reference.sheetEnd, text: written));
        }
      case SheetDeleted():
        changes.add(_lost(reference));
      case RowsInserted(:final at, :final count):
        _shift(changes, source, reference, rows: true, (low, high) => _inserted(low, high, at, count, maxRows));
      case RowsDeleted(:final at, :final count):
        _shift(changes, source, reference, rows: true, (low, high) => _deleted(low, high, at, count));
      case ColumnsInserted(:final at, :final count):
        _shift(changes, source, reference, rows: false, (low, high) => _inserted(low, high, at, count, maxColumns));
      case ColumnsDeleted(:final at, :final count):
        _shift(changes, source, reference, rows: false, (low, high) => _deleted(low, high, at, count));
      case CellsMoved():
        _move(changes, source, reference, edit, newHome);
    }
  }
  return changes;
}

/// Moves a reference to [edit]'s sheet with its cells, and names its sheet where
/// the formula, which is on [home] now, needs it.
void _move(List<_Change> changes, String source, FormulaReference reference, CellsMoved edit, String home) {
  final from = edit.from, cells = reference.range(from.sheet);
  final moves =
      cells.top >= from.top && cells.bottom <= from.bottom && cells.left >= from.left && cells.right <= from.right;
  final sheet = moves ? edit.to : edit.sheet;
  if (reference.sheet == null) {
    if (!_sameName(sheet, home)) {
      changes.add((start: reference.start, end: reference.start, text: '${quoteSheetName(sheet)}!'));
    }
  } else if (!_sameName(sheet, edit.sheet)) {
    changes.add((start: reference.sheetStart, end: reference.sheetEnd, text: quoteSheetName(sheet)));
  }
  if (!moves) return;
  for (final point in [reference.first, ?reference.last]) {
    final row = point.row;
    _movePoint(
      changes,
      source,
      point,
      point.column + edit.column - from.left,
      row == null ? null : row + edit.row - from.top,
    );
  }
}

typedef _Span = ({int low, int high});

/// Applies [move] to the reference's rows or columns, each end staying where
/// it is written in a reversed range.
void _shift(
  List<_Change> changes,
  String source,
  FormulaReference reference,
  _Span? Function(int low, int high) move, {
  required bool rows,
}) {
  final first = reference.first;
  final last = reference.last ?? first;
  // Whole columns don't follow row edits.
  if (rows && first.row == null) return;
  final a = rows ? first.row! : first.column;
  final b = rows ? last.row! : last.column;
  final span = a <= b ? move(a, b) : move(b, a);
  if (span == null) {
    changes.add(_lost(reference));
    return;
  }
  void write(ReferencePoint point, int to) =>
      _movePoint(changes, source, point, rows ? point.column : to, rows ? to : point.row);
  write(first, a <= b ? span.low : span.high);
  if (reference.last != null) write(last, a <= b ? span.high : span.low);
}

_Span? _inserted(int low, int high, int at, int count, int size) {
  final newLow = low >= at ? low + count : low;
  final newHigh = high >= at ? high + count : high;
  if (newLow >= size) return null;
  return (low: newLow, high: newHigh < size ? newHigh : size - 1);
}

_Span? _deleted(int low, int high, int at, int count) {
  final after = at + count;
  if (low >= at && high < after) return null;
  return (
    low: low < at ? low : (low < after ? at : low - count),
    high: high < at ? high : (high < after ? at - 1 : high - count),
  );
}

/// Whether two sheet names are the same without case.
bool _sameName(String a, String b) => foldText(a) == foldText(b);

final RegExp _plainName = RegExp(r'^[A-Za-z_][A-Za-z0-9_.]*$');

/// Names that read as something else without quotes: cells, `R1C1` and
/// booleans.
final RegExp _ambiguousName = RegExp(r'^(?:[A-Z]{1,3}\d+|R\d*(?:C\d*)?|C\d*|TRUE|FALSE)$', caseSensitive: false);

/// A sheet's name as a formula writes it, quoted where it needs to be.
String quoteSheetName(String name) =>
    _plainName.hasMatch(name) && !_ambiguousName.hasMatch(name) ? name : "'${name.replaceAll("'", "''")}'";
