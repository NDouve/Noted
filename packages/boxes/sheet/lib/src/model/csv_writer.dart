// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart' show flowCsvGuard;
import 'package:noted_core/sheet.dart';

/// A file made from a box.
final class SheetExport {
  const SheetExport(this.bytes, this.notice);

  /// Null when no file could be made; [notice] says why.
  final Uint8List? bytes;

  /// What the file doesn't have, or null.
  final String? notice;
}

/// The most fields, blanks included, of a CSV file.
const int maxCsvFields = 20000000;

/// One sheet as CSV (RFC 4180, CRLF, UTF-8 with a byte order mark): dates as
/// ISO, numbers unformatted, formulas as their [results]. A text a spreadsheet
/// would run gets the guard apostrophe the flow export writes.
///
/// [results] is null when the formulas are over the work limit; then a sheet
/// with formulas makes no file.
SheetExport sheetToCsv(SheetData data, int sheet, CalculationResult? results) {
  final source = data.sheets[sheet];
  final columns = source.usedColumns;
  if (source.usedRows * columns > maxCsvFields) {
    return const SheetExport(null, 'The cells are too far apart for a CSV file.');
  }
  final shown = ShownValues(data, results);
  final text = StringBuffer('\ufeff');
  var opaque = 0, row = 0, pending = false, formulas = false, formatted = false;
  void blankRows(int end) {
    for (; row < end; row++) {
      text
        ..write(',' * (columns - 1))
        ..write('\r\n');
    }
  }

  source.visitRows(0, source.usedRows - 1, (at, cells) {
    blankRows(at);
    var next = 0;
    for (var i = 0; i < cells.length && cells.columnAt(i) < columns; i++) {
      final column = cells.columnAt(i), cell = cells.cells[i];
      text.write(',' * (column - next));
      next = column;
      if (cell.isOpaque) {
        opaque++;
        continue;
      }
      formulas |= cell.content is FormulaContent;
      formatted |= cell.style != null;
      final value = shown.valueAt(sheet, at, column);
      if (value == null) {
        if (cell.content != null) pending = true;
        continue;
      }
      text.write(_field(value, cell));
    }
    text
      ..write(',' * (columns - 1 - next))
      ..write('\r\n');
    row = at + 1;
    return !pending;
  });
  if (pending) {
    return const SheetExport(null, 'Too many calculations, so the formulas have no values for a CSV file.');
  }
  final others = [
    for (final (i, other) in data.sheets.indexed)
      if (i != sheet) other.name,
  ];
  final notices = [
    if (others.isNotEmpty) 'Only "${source.name}" is in the file. Left out: ${others.join(', ')}.',
    if (formulas) 'Formulas are written as their results.',
    if (formatted) 'Formatting is left out.',
    if (opaque > 0) '$opaque ${opaque == 1 ? 'cell' : 'cells'} from a newer version of Noted left blank.',
  ];
  return SheetExport(utf8.encode(text.toString()), notices.isEmpty ? null : notices.join(' '));
}

String _field(CellValue value, SheetCell cell) {
  if (value is NumberValue) {
    final kind = cell.style?.format?.kind;
    final isDate = kind == SheetFormatKind.date || kind == SheetFormatKind.datetime;
    // A number that is no date stays one.
    return (isDate ? DateValue.fromSerial(value.value)?.text : null) ?? shortestDecimal(value.value);
  }
  final text = value is TextValue ? flowCsvGuard(value.value) : value.text;
  // Some programs split a file at `;` or tab, whatever its name says.
  return text.contains(RegExp('[,;"\t\r\n]')) ? '"${text.replaceAll('"', '""')}"' : text;
}
