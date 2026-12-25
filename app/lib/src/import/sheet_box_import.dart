// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart' show IncomingFile;

import 'convert.dart' show ImportRunner, runInIsolate;
import 'csv.dart';
import 'csv_delimiter.dart';
import 'import_format.dart';
import 'import_limits.dart';
import 'import_text.dart';
import 'xlsx_to_sheet.dart';

/// What [convertToSheetBox] made: the in-memory sheet file for the Sheet
/// module, or why not. Plain data, so it crosses isolates.
final class ConvertedSheetBox {
  const ConvertedSheetBox({this.file, this.error, this.report = const [], this.notice});

  final IncomingFile? file;

  /// Follows the file's name.
  final String? error;

  /// What didn't come over, a line for each kind.
  final List<String> report;

  /// How the file was read, if the user should know.
  final String? notice;
}

/// Converts the `.csv`, `.tsv` or `.xlsx` [bytes] of a file called [name] to a
/// sheet box's `<stem>.noted-sheet.json` in an isolate. Nothing is written. A
/// file over a cap of the box is refused, never cut. [delimiter] is the one
/// the user chose for a CSV; without it the likeliest is taken.
Future<ConvertedSheetBox> convertToSheetBox(
  ImportFormat format,
  String name,
  Uint8List bytes,
  ImportLimits limits, {
  CsvDelimiter? delimiter,
  ImportRunner run = runInIsolate,
}) => run(() => convertToSheetBoxNow(format, name, bytes, limits, delimiter: delimiter));

/// [convertToSheetBox] in the calling isolate.
ConvertedSheetBox convertToSheetBoxNow(
  ImportFormat format,
  String name,
  Uint8List bytes,
  ImportLimits limits, {
  CsvDelimiter? delimiter,
  SheetLimits caps = const SheetLimits(),
}) {
  try {
    String? notice;
    String decode() {
      final decoded = decodeImportText(name, bytes);
      notice = decoded.notice;
      return decoded.text;
    }
    final build = switch (format) {
      ImportFormat.csv => csvToSheet(decode(), delimiter ?? csvDelimiters(name, bytes).first, caps: caps),
      ImportFormat.sheet => xlsxToSheet(bytes, limits, caps: caps),
      _ => throw const ImportException('can’t be imported as a sheet'),
    };
    switch (build) {
      case SheetBuildRefused(:final message):
        // The notice puts its own full stop.
        return ConvertedSheetBox(error: message.replaceFirst(RegExp(r'\.$'), ''));
      case SheetBuilt(:final data, :final report):
        if (data.filled == 0) throw const ImportException('has nothing to import');
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        return ConvertedSheetBox(
          file: IncomingFile('$stem$sheetFileSuffix', encodeSheetFile(data)),
          report: [for (final entry in report.entries) entry.text],
          notice: notice,
        );
    }
  } on ImportException catch (e) {
    return ConvertedSheetBox(error: e.reason);
  } on Object {
    return const ConvertedSheetBox(error: 'can’t be read');
  }
}

/// A new box's sheet has the same name.
const String _csvSheetName = 'Sheet 1';

/// Reads the [text] of a CSV for a Sheet box: one sheet, each field as
/// [readImported] reads it. An empty line is an empty row.
SheetBuild csvToSheet(String text, CsvDelimiter delimiter, {SheetLimits caps = const SheetLimits()}) {
  final builder = SheetBuilder(limits: caps)..startSheet(_csvSheetName);
  var row = 0, column = 0;
  scanCsv(
    text,
    delimiter.character,
    field: (value, _) {
      final content = readImported(value);
      return content == null ? ++column > 0 : builder.addCell(row, column++, content);
    },
    endRow: () {
      row++;
      column = 0;
      return true;
    },
  );
  return builder.finish();
}
