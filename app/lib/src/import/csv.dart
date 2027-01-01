// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'csv_delimiter.dart';
import 'import_limits.dart';
import 'import_result.dart';
import 'import_text.dart';
import 'sheet_blocks.dart';

/// A `.csv` or `.tsv` as one table: RFC 4180 quoting, a quoted
/// cell may hold a newline (kept as a line break inside the cell). The same
/// row and column limits as a sheet.
BlocksResult csvToBlocks(Uint8List bytes, ImportLimits limits, String fileName, {required CsvDelimiter delimiter}) {
  final (:text, :notice) = decodeImportText(fileName, bytes);
  final made = sheetsToBlocks([csvSheet(text, limits, delimiter.character)], limits, fileName);
  return BlocksResult(made.blocks, [
    ...made.notices,
    ?delimiterNotice(fileName, bytes),
    ?notice,
  ]);
}

/// Reads the fields of [text] (RFC 4180): [field] gets each with its line
/// breaks as `\n`, and whether it was quoted; [endRow] ends a line, an empty
/// one too. Reading stops when either gives false.
///
/// Gives the line, from 1, of a quote that is never closed, whose field has all
/// that comes after it; null when there is none.
int? scanCsv(
  String text,
  String delimiter, {
  required bool Function(String value, bool quoted) field,
  required bool Function() endRow,
}) {
  final d = delimiter.codeUnitAt(0);
  final cell = StringBuffer();
  var quoted = false; // inside quotes
  var wasQuoted = false; // the cell began with a quote
  var fields = false; // the line has a field already
  var line = 1, quoteLine = 1; // of the file, and of the last opening quote

  bool endCell() {
    final more = field(cell.toString(), wasQuoted);
    cell.clear();
    wasQuoted = false;
    fields = true;
    return more;
  }

  bool endLine() {
    if (!endCell()) return false;
    fields = false;
    return endRow();
  }

  var i = text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF ? 1 : 0;
  final n = text.length;
  while (i < n) {
    final c = text.codeUnitAt(i);
    // The \n of a \r\n is skipped below.
    if (c == 0x0A || c == 0x0D) line++;
    if (quoted) {
      if (c == 0x22) {
        if (i + 1 < n && text.codeUnitAt(i + 1) == 0x22) {
          cell.writeCharCode(0x22);
          i++;
        } else {
          quoted = false;
        }
      } else if (c == 0x0D) {
        if (i + 1 < n && text.codeUnitAt(i + 1) == 0x0A) i++;
        cell.write('\n');
      } else {
        cell.writeCharCode(c);
      }
    } else if (c == 0x22 && cell.isEmpty && !wasQuoted) {
      quoted = true;
      wasQuoted = true;
      quoteLine = line;
    } else if (c == d) {
      if (!endCell()) return null;
    } else if (c == 0x0A || c == 0x0D) {
      if (c == 0x0D && i + 1 < n && text.codeUnitAt(i + 1) == 0x0A) i++;
      if (!endLine()) return null;
    } else {
      cell.writeCharCode(c);
    }
    i++;
  }
  if (cell.isNotEmpty || wasQuoted || fields) endLine();
  return quoted ? quoteLine : null;
}

/// The cells of [text] as one [SheetData] with no name.
SheetData csvSheet(String text, ImportLimits limits, String delimiter) {
  final cells = <int, Map<int, String>>{};
  var rowsCut = false, columnsCut = false;
  var row = 0, col = 0;
  var any = false; // something in the row
  scanCsv(
    text,
    delimiter,
    field: (v, quoted) {
      if (v.isNotEmpty || quoted) any = true;
      if (v.isNotEmpty) {
        if (row >= limits.rows) {
          rowsCut = true;
        } else if (col >= limits.columns) {
          columnsCut = true;
        } else {
          (cells[row] ??= {})[col] = cutUtf8(v, noteCellReadMax);
        }
      }
      col++;
      return true;
    },
    endRow: () {
      if (any || col > 1) row++;
      col = 0;
      any = false;
      // Rows past the limit are only looked at for being non-empty.
      if (row <= limits.rows + 1) return true;
      rowsCut = rowsCut || cells.isNotEmpty;
      return false;
    },
  );
  return gridOf(null, cells, rowsCut: rowsCut, columnsCut: columnsCut);
}
