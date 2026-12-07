// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_canvas/noted_canvas.dart' show IncomingFile;
import 'package:noted_core/noted_core.dart';

import 'csv.dart';
import 'import_limits.dart';

/// How much of a CSV is read for its header before the dialog.
const int csvHeaderReadBytes = 64 * 1024;

String _delimiter(String name) => name.toLowerCase().endsWith('.tsv') ? '\t' : ',';

/// [platform] with a flow's row limit: 2,000 items and the header.
ImportLimits flowCsvLimits(ImportLimits platform) => ImportLimits(
  sourceBytes: platform.sourceBytes,
  entryBytes: platform.entryBytes,
  archiveBytes: platform.archiveBytes,
  entries: platform.entries,
  xmlDepth: platform.xmlDepth,
  rows: flowCsvMaxRows,
  columns: platform.columns,
  noteBoxes: platform.noteBoxes,
  noteBytes: platform.noteBytes,
  noteCells: platform.noteCells,
);

/// Whether the CSV or TSV [bytes] of a file called [name] can be imported as
/// a flow: its header (the first row, read from the first
/// [csvHeaderReadBytes]) has a name or title column and a start or end
/// column.
bool csvFitsFlow(String name, Uint8List bytes, ImportLimits platform) {
  final head = bytes.length > csvHeaderReadBytes ? Uint8List.sublistView(bytes, 0, csvHeaderReadBytes) : bytes;
  final limits = flowCsvLimits(platform);
  final sheet = csvSheet(
    utf8.decode(head, allowMalformed: true),
    ImportLimits(
      sourceBytes: limits.sourceBytes,
      entryBytes: limits.entryBytes,
      archiveBytes: limits.archiveBytes,
      rows: 1,
      columns: limits.columns,
    ),
    _delimiter(name),
  );
  return sheet.rows.isNotEmpty && flowCsvHeaderFits(sheet.rows.first);
}

/// What [csvToFlowFile] made: the in-memory flow file for the flow module,
/// or why not, and the one notice.
final class CsvFlow {
  const CsvFlow({this.file, this.error, this.notice});

  final IncomingFile? file;

  /// Follows the file's name.
  final String? error;
  final String? notice;
}

/// Maps the CSV or TSV [bytes] of a file called [name] to a flow (parsed by
/// [csvSheet] with [flowCsvLimits], mapped by [flowFromCsvRows]) and hands it
/// over as an in-memory `<stem>.noted-flow.json`. Nothing is written.
CsvFlow csvToFlowFile(String name, Uint8List bytes, ImportLimits platform) {
  try {
    final sheet = csvSheet(utf8.decode(bytes, allowMalformed: true), flowCsvLimits(platform), _delimiter(name));
    final r = flowFromCsvRows(sheet.rows, rowsCut: sheet.rowsCut);
    final data = r.data;
    if (data == null) return CsvFlow(error: r.error ?? 'can’t be read');
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return CsvFlow(file: IncomingFile('$stem$flowFileSuffix', encodeFlowFile(data)), notice: r.notice(name));
  } on Object {
    return const CsvFlow(error: 'can’t be read');
  }
}
