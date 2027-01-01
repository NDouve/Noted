// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowCsvGuard;
import 'package:noted_core/sheet.dart';

import 'sheet_edit.dart';
import 'typed_input.dart';

/// The most cells, blanks included, that one copy writes as text.
const int maxCopiedCells = 1000000;

/// Cells copied from a box: the text for the clipboard, and the cells
/// themselves for a paste in Noted.
final class SheetClip {
  const SheetClip._(this.sheet, this.range, this.rows, this.columns, this.cells, this.text, [this._left]);

  /// The id of the sheet the copy was made on.
  final String sheet;

  /// The selection that was copied. It may go on past [rows] and [columns].
  final CellRange range;

  /// Where the copy was made.
  int get row => range.top;
  int get column => range.left;

  final int rows;
  final int columns;

  /// The stored cells by [placeOf], counted from the copy's first cell.
  final Map<int, SheetCell> cells;

  /// Tab-separated text of what the cells showed.
  final String text;

  /// The box as the cut left it, for cells that were cut; null for a copy.
  final SheetData? _left;

  /// This copy as a cut, which left [data] without the cells.
  SheetClip cutFrom(SheetData data) => SheetClip._(sheet, range, rows, columns, cells, text, data);

  /// This clip once [before] has become [data], which [undo] takes back. A cut
  /// stays one while every cell keeps its place and every sheet its name.
  SheetClip after(SheetData before, SheetData data, SheetEdit undo) {
    final keeps = undo.steps.every(
      (step) => switch (step) {
        // The step back for a new sheet takes it.
        PutCells() || MoveSheet() || TakeSheet() || SetSheet(name: null) => true,
        SetSheet() || PutSheet() || SpliceRows() || SpliceColumns() => false,
      },
    );
    return keeps && movesIn(before) ? cutFrom(data) : this;
  }

  /// Whether a paste in [data] moves the cells: they were cut, the box is as
  /// the cut left it, and nothing is in their place. Else it copies them: a
  /// second paste, one after an outside change, or one in another box.
  bool movesIn(SheetData data) {
    if (_left == null || _left != data) return false;
    var blank = true;
    data.sheets[data.indexOf(sheet)].visitRows(range.top, range.bottom, (row, cells) {
      for (var i = cells.firstAt(range.left); blank && i < cells.length && cells.columnAt(i) <= range.right; i++) {
        blank = !cells.cells[i].isFilled;
      }
      return blank;
    });
    return blank;
  }

  /// Whether the clipboard still holds this copy. A platform may change the
  /// line breaks.
  bool matches(String clipboard) => _unified(clipboard) == _unified(text);

  /// Whether a paste of [text] alone gives every value that a cut clears: not a
  /// formula, a number with more digits than it showed, or the text `5`.
  bool get textHasAll {
    final fields = parseTabbedText(text);
    return cells.entries.every((entry) {
      final cell = entry.value, row = rowOf(entry.key), column = columnOf(entry.key);
      return !cell.isFilled ||
          cell.cached == null && cell.extra.isEmpty && readPasted(fields[row][column]).content == cell.content;
    });
  }

  static String _unified(String text) => text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

/// Copies [range]; a part of it past the used rows and columns is left out.
/// Null when it is over [maxCopiedCells].
SheetClip? copyCells(ShownValues shown, CellRange range) {
  final sheet = shown.data.sheets[range.sheet];
  // Whole columns and rows end where the cells do; other blanks are copied.
  final bottom = range.bottom == maxRows - 1 ? _least(range.bottom, sheet.storedRows - 1, range.top) : range.bottom;
  final right = range.right == maxColumns - 1 ? _least(range.right, sheet.storedColumns - 1, range.left) : range.right;
  final rows = bottom - range.top + 1, columns = right - range.left + 1;
  if (rows * columns > maxCopiedCells) return null;
  final cells = <int, SheetCell>{};
  final text = StringBuffer();
  for (var row = range.top; row <= bottom; row++) {
    final stored = sheet.rowAt(row);
    var next = range.left;
    if (stored != null) {
      for (var i = stored.firstAt(range.left); i < stored.length && stored.columnAt(i) <= right; i++) {
        final column = stored.columnAt(i), cell = stored.cells[i];
        text
          ..write('\t' * (column - next))
          ..write(_field(shown, cell, range.sheet, row, column));
        next = column;
        cells[placeOf(row - range.top, column - range.left)] = cell;
      }
    }
    text
      ..write('\t' * (right - next))
      ..write('\r\n');
  }
  return SheetClip._(sheet.id, range, rows, columns, cells, text.toString());
}

int _least(int whole, int used, int first) => used < first ? first : (used < whole ? used : whole);

/// A number as a format can show it without a currency symbol, or with one
/// that no spreadsheet reads as part of a formula.
final RegExp _harmlessNumber = RegExp(r'^[+-]?[$€£¥]?[\d,.]+(?:[eE][+-]?\d+)?%?$');

String _field(ShownValues shown, SheetCell cell, int sheet, int row, int column) {
  final shownText = shown.textOf(cell, sheet, row, column);
  final value = shown.valueAt(sheet, row, column);
  final isNumber = (value is NumberValue || value is DateValue) && _harmlessNumber.hasMatch(shownText);
  final text = isNumber ? shownText : flowCsvGuard(shownText);
  final quoted = text.startsWith('"') || text.contains(RegExp('[\t\r\n]'));
  return quoted ? '"${text.replaceAll('"', '""')}"' : text;
}

/// The rows and fields of tab-separated text.
///
/// A field in quotes may hold tabs, line breaks and doubled quotes. A quote
/// that nothing closes is an ordinary character, so it never takes the rest of
/// the text into its cell. One line break at the end starts no row.
List<List<String>> parseTabbedText(String text) {
  final rows = <List<String>>[];
  final quotes = _Quotes(text);
  var row = <String>[];
  var at = 0;
  while (true) {
    var end = -1;
    if (at < text.length && text.codeUnitAt(at) == 0x22) {
      final close = quotes.closing(at);
      if (close >= 0 && (close + 1 == text.length || _isBreak(text.codeUnitAt(close + 1)))) {
        row.add(text.substring(at + 1, close).replaceAll('""', '"'));
        end = close + 1;
      }
    }
    if (end < 0) {
      end = at;
      while (end < text.length && !_isBreak(text.codeUnitAt(end))) {
        end++;
      }
      row.add(text.substring(at, end));
    }
    if (end < text.length && text.codeUnitAt(end) == 0x09) {
      at = end + 1;
      continue;
    }
    rows.add(row);
    row = [];
    if (end < text.length && text.startsWith('\r\n', end)) end++;
    at = end + 1;
    if (at >= text.length) return rows;
  }
}

bool _isBreak(int unit) => unit == 0x09 || unit == 0x0a || unit == 0x0d;

/// Finds closing quotes in one pass over the text, however many opening ones
/// have none.
final class _Quotes {
  _Quotes(this._text);

  final String _text;

  /// The last quote of the first run of an odd number of quotes at or after
  /// some place already passed; the length of the text if there is none.
  int _next = -1;

  /// The quote that closes the one at [open], or -1.
  int closing(int open) {
    var end = open + 1;
    while (end < _text.length && _text.codeUnitAt(end) == 0x22) {
      end++;
    }
    if ((end - open).isEven) return end - 1;
    if (_next < end) _next = _oddRunFrom(end);
    return _next < _text.length ? _next : -1;
  }

  int _oddRunFrom(int start) {
    var at = start;
    while (true) {
      final first = _text.indexOf('"', at);
      if (first < 0) return _text.length;
      at = first;
      while (at < _text.length && _text.codeUnitAt(at) == 0x22) {
        at++;
      }
      if ((at - first).isOdd) return at - 1;
    }
  }
}
