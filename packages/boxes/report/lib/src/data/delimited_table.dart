// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'source_table.dart';
import 'file_text.dart';
import 'refusal.dart';
import 'report_limits.dart';
import 'run_token.dart';

/// A CSV file. Every value is text; a cell that its row doesn't have is null.
final class DelimitedTable implements SourceTable, PointsMayGroup {
  DelimitedTable._(this.columns, this.delimiter, this._cells, this._starts);

  /// The delimiter of a file that is one column.
  static const String noDelimiter = '';

  /// The delimiters a file can have.
  static const List<String> delimiters = [',', ';', '\t', noDelimiter];

  /// Reads UTF-8 text, with or without a byte order mark.
  ///
  /// The [delimiter] is found when it isn't given, and then in
  /// [DelimitedTable.delimiter]. The first row names the columns when
  /// [hasHeader]; a column beyond it has an empty name. A row whose fields are
  /// all empty is skipped, except for a quoted one in a table of one column. A
  /// quote that isn't closed or has text behind it is refused, since the rest of
  /// the file can't be trusted.
  ///
  /// Throws a [ReportRefusal]. Null when the run was cancelled.
  static Future<DelimitedTable?> parse(
    Uint8List bytes, {
    String? delimiter,
    bool hasHeader = true,
    RunToken? token,
    ReportLimits limits = const ReportLimits(),
  }) async {
    if (delimiter != null && !delimiters.contains(delimiter)) throw ArgumentError.value(delimiter, 'delimiter');
    limits.checkFile(bytes.length);
    final run = token ?? RunToken();
    if (run.isCancelled) return null;
    final used = delimiter ?? _findDelimiter(bytes);
    final reader = _FieldReader(bytes, textStart(bytes), bytes.length, used);

    var needsHeader = hasHeader;
    final cells = <String>[], starts = <int>[0], names = <String>[];
    var width = 0, column = 0, worked = 0;
    var isEmptyRow = true;
    while (reader.next()) {
      column++;
      // The rows are checked at the end of the row, which may be skipped.
      limits.checkTable(0, column);
      (needsHeader ? names : cells).add(reader.text);
      if (!reader.isEmpty) isEmptyRow = false;
      if (reader.endsRow) {
        final isQuotedEmpty = column == 1 && width <= 1 && reader.isQuoted;
        if (isEmptyRow && !isQuotedEmpty) {
          needsHeader ? names.clear() : cells.length = starts.last;
        } else {
          width = math.max(width, column);
          limits.checkTable(needsHeader ? 0 : starts.length, width);
          if (!needsHeader) starts.add(cells.length);
          needsHeader = false;
        }
        column = 0;
        isEmptyRow = true;
      }
      if (reader.position - worked >= ReportLimits.bytesPerSlice) {
        run.work += reader.position - worked;
        worked = reader.position;
        if (!await run.pause()) return null;
      }
    }
    run.work += reader.position - worked;

    final columns = columnsNamed([
      for (var i = 0; i < width; i++) hasHeader ? (i < names.length ? names[i] : '') : columnLetter(i),
    ]);
    return DelimitedTable._(List.unmodifiable(columns), used, cells, starts);
  }

  @override
  final List<TableColumn> columns;

  /// The delimiter of the file, or [noDelimiter].
  final String delimiter;

  final List<String> _cells;

  /// Where each row starts in [_cells], and where the last one ends.
  final List<int> _starts;

  @override
  int get rowCount => _starts.length - 1;

  @override
  bool get isUntyped => true;

  /// A semicolon is used where the comma is the decimal mark.
  @override
  bool get pointsMayGroup => delimiter == ';';

  @override
  String? valueAt(int row, int column) {
    final index = _starts[row] + column;
    return index < _starts[row + 1] ? _cells[index] : null;
  }
}

/// How much of a file says what its delimiter is.
const int _sampleBytes = 64 * 1024;
const int _sampleRows = 50;

/// The delimiter that splits most of the first rows into as many fields as the
/// very first. When two do so equally, the comma loses: it is also a decimal
/// mark. When none splits the first row, the file is one column.
String _findDelimiter(Uint8List bytes) {
  var best = DelimitedTable.noDelimiter, bestShare = 0.0;
  for (final candidate in const ['\t', ';', ',']) {
    final share = _evenShare(bytes, candidate);
    if (share > bestShare) (best, bestShare) = (candidate, share);
  }
  return best;
}

/// The share of the first rows that are as wide as the first one, or 0 when
/// that has one field. A row that can't be read ends the count as an uneven one,
/// so that a damaged file is still read with its delimiter, and refused.
double _evenShare(Uint8List bytes, String delimiter) {
  final end = math.min(bytes.length, _sampleBytes);
  final reader = _FieldReader(bytes, textStart(bytes), end, delimiter);
  final widths = <int>[];
  var width = 0, unread = 0;
  var isEmptyRow = true;
  try {
    while (widths.length < _sampleRows && reader.next()) {
      width++;
      if (!reader.isEmpty) isEmptyRow = false;
      if (!reader.endsRow) continue;
      // The sample can end inside a row.
      final isCut = reader.position == end && end < bytes.length;
      if (isCut ? widths.isEmpty : !isEmptyRow) widths.add(width);
      width = 0;
      isEmptyRow = true;
    }
  } on ReportRefusal {
    unread = 1;
    if (widths.isEmpty) widths.add(width + 1);
  }
  if (widths.isEmpty || widths.first < 2) return 0;
  return widths.where((width) => width == widths.first).length / (widths.length + unread);
}

/// Finds the fields of a delimited file one by one, before they are decoded.
/// UTF-8 keeps the bytes of ASCII characters for themselves.
final class _FieldReader {
  _FieldReader(this.bytes, this.position, this.end, String delimiter)
    : delimiter = delimiter.isEmpty ? -1 : delimiter.codeUnitAt(0);

  final Uint8List bytes;
  final int end;

  /// The byte between two fields, or -1, which no byte is.
  final int delimiter;

  /// The first byte that isn't read.
  int position;

  /// Whether the field was the last of its row.
  bool endsRow = true;

  int _start = 0, _end = 0;
  bool _hasQuotes = false;

  /// Whether the field stands in quotation marks.
  bool isQuoted = false;

  bool get isEmpty => _start == _end;

  String get text {
    final text = decodeText(bytes, _start, _end);
    return _hasQuotes ? text.replaceAll('""', '"') : text;
  }

  /// Moves to the next field. False at the end.
  bool next() {
    if (position >= end && endsRow) return false;
    isQuoted = position < end && bytes[position] == _quote;
    _hasQuotes = false;
    if (isQuoted) {
      final opened = position++;
      _start = position;
      while (true) {
        if (position >= end) {
          throw ReportRefusal.badFile('Line ${lineAt(bytes, opened)}: a quotation mark is opened and never closed.');
        }
        if (bytes[position++] != _quote) continue;
        if (position >= end || bytes[position] != _quote) break;
        _hasQuotes = true;
        position++;
      }
      _end = position - 1;
      if (position < end && !_isStop(bytes[position])) {
        throw ReportRefusal.badFile('Line ${lineAt(bytes, position)}: there is text behind a closing quotation mark.');
      }
    } else {
      _start = position;
      while (position < end && !_isStop(bytes[position])) {
        position++;
      }
      _end = position;
    }
    endsRow = position >= end || bytes[position] != delimiter;
    if (position < end) {
      final stop = bytes[position++];
      if (stop == _return && position < end && bytes[position] == _newline) position++;
    }
    return true;
  }

  bool _isStop(int byte) => byte == delimiter || byte == _newline || byte == _return;

  static const int _quote = 0x22, _newline = 0x0A, _return = 0x0D;
}
