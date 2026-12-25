// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'refusal.dart';

/// How much a report reads and draws. What is over a cap is refused as a
/// whole; only drawing cuts, and says so.
final class ReportLimits {
  const ReportLimits({
    this.fileBytes = 20 * megabyte,
    this.rows = 100000,
    this.fields = 200,
    this.cells = 1000000,
    this.groups = 5000,
    this.measures = 8,
    this.drawnGroups = 200,
    this.drawnPoints = 5000,
  });

  static const int megabyte = 1024 * 1024;

  /// The rows a query reads before it looks at its token.
  static const int rowsPerSlice = 2000;

  /// The bytes a parser reads before it looks at its token.
  static const int bytesPerSlice = 256 * 1024;

  /// The comparisons a sort makes before it looks at its token.
  static const int comparisonsPerSlice = 20000;

  final int fileBytes;

  /// The rows of a table, without its header row.
  final int rows;
  final int fields;

  /// Rows times columns.
  final int cells;

  /// The groups of a query, or its bins.
  final int groups;
  final int measures;

  /// The bars, slices and table groups that are drawn.
  final int drawnGroups;

  /// The scatter points that are drawn.
  final int drawnPoints;

  void checkFile(int bytes) {
    if (bytes <= fileBytes) return;
    throw _tooLarge('The file is larger than ${_count(fileBytes ~/ megabyte)} MB.');
  }

  /// Refuses a table of [rowCount] rows by [columnCount] columns.
  void checkTable(int rowCount, int columnCount) {
    if (columnCount > fields) throw _tooLarge('The source has more than ${_count(fields)} columns.');
    if (rowCount > rows) throw _tooLarge('The source has more than ${_count(rows)} rows.');
    if (rowCount * columnCount > cells) throw _tooLarge('The source has more than ${_count(cells)} cells.');
  }

  void checkGroups(int count) {
    if (count > groups) throw _tooLarge('The result has more than ${_count(groups)} groups.');
  }

  void checkMeasures(int count) {
    if (count > measures) throw _tooLarge('A visual can have ${_count(measures)} values at most.');
  }

  /// The line under a drawing that shows [shown] of [total], or null when it
  /// shows all.
  static String? cutLine(int shown, int total) =>
      shown >= total ? null : 'Showing ${_count(shown)} of ${_count(total)}.';

  static ReportRefusal _tooLarge(String sentence) => ReportRefusal(NoteCode.tooLarge, sentence);

  /// `100,000`.
  static String _count(int value) => '$value'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
}
