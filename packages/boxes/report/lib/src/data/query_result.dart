// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'data_field.dart';
import 'query.dart';
import 'refusal.dart';

/// The answer to a query: its rows, or why there are none.
final class QueryResult {
  const QueryResult({
    required this.keys,
    required this.rows,
    required this.axes,
    required this.notes,
    required this.matchedRows,
    this.totals = const {},
    this.topCut,
    this.invalidValues = const [],
    this.ignoredFilters = const [],
    this.years = const {},
  }) : refusal = null;

  /// A result that holds nothing of the source.
  QueryResult.refused(ReportRefusal this.refusal)
    : keys = const [],
      rows = const [],
      axes = const ResultAxes(),
      notes = [refusal.code],
      matchedRows = 0,
      totals = const {},
      topCut = null,
      invalidValues = const [],
      ignoredFilters = const [],
      years = const {};

  final ReportRefusal? refusal;

  /// What each row holds, in its order: `dimension`, `series` and the ids of
  /// the measures; the ids of the fields; `x`, `y` and `series`; or
  /// `lower`, `upper` and `count`.
  final List<String> keys;

  /// All rows, also those a drawing leaves out.
  final List<List<Object?>> rows;
  final ResultAxes axes;

  /// In the order of [NoteCode].
  final List<NoteCode> notes;

  /// The rows of the table that pass the filters.
  final int matchedRows;

  /// Each measure over all matching rows, also those outside the top N.
  final Map<String, double?> totals;
  final TopCut? topCut;

  /// The fields with values that don't fit their type, which count as null. A
  /// field that filters is counted in every row, the others in the rows that
  /// match.
  final List<({DataField field, int count})> invalidValues;

  /// The filters that don't apply to this source.
  final List<Filter> ignoredFilters;

  /// The ids of the number fields that read as years, in all rows of the table.
  final Set<String> years;

  /// Whether the values of [field] are years, or those that [by] makes of it: the
  /// lowest of some years is one, their average is a number.
  bool isYears(String? field, [Aggregation? by]) =>
      years.contains(field) && (by == null || by == Aggregation.min || by == Aggregation.max);
}

/// The groups that a top N kept of all it had, and the value of the last one.
typedef TopCut = ({int kept, int of, double? cutoff});

/// The data's own ranges, without padding or ticks. What a result has no use
/// for is null.
final class ResultAxes {
  const ResultAxes({this.dimension, this.values = const [], this.x, this.y, this.edges});

  /// The dimensions, in the order of the rows.
  final List<Object?>? dimension;

  /// The range of each value axis; null when no group has a value.
  final List<AxisRange?> values;

  /// The ranges of points; null when there are none.
  final AxisRange? x;
  final AxisRange? y;

  /// The edges of bins.
  final List<double>? edges;
}

typedef AxisRange = ({double min, double max});
