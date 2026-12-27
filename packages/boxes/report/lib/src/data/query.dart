// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'aggregate.dart';
import 'data_field.dart';
import 'source_table.dart';
import 'refusal.dart';

export 'aggregate.dart' show Aggregation;

/// What a query reads.
sealed class QuerySource {
  const QuerySource();
}

final class TableSource extends QuerySource {
  const TableSource(this.table);

  final SourceTable table;
}

/// A source that can't be read now. Nothing of it reaches the result.
final class UnavailableSource extends QuerySource {
  const UnavailableSource(this.refusal);

  final ReportRefusal refusal;
}

/// A question to a table. Fields are named by [DataField.id].
sealed class Query {
  const Query({required this.fields, this.filters = const []});

  final List<DataField> fields;

  /// A row has to pass all of them.
  final List<Filter> filters;
}

/// Groups of rows by a dimension, and a series within it.
final class GroupQuery extends Query {
  const GroupQuery({
    required super.fields,
    super.filters,
    this.dimension,
    this.bucket,
    this.series,
    this.measures = const [],
    this.sort,
    this.top,
    this.alwaysOneRow = false,
    this.keepsDimensions = true,
    this.isWhole = false,
    this.valueAxes = const [],
  });

  /// Without a dimension all rows are one group.
  final String? dimension;

  /// The part of the calendar that dates in the dimension are grouped by.
  final DateBucket? bucket;
  final String? series;
  final List<Measure> measures;

  /// By a measure's id, or by the dimension when null. The dimension
  /// goes up by default.
  final QuerySort? sort;
  final TopGroups? top;

  /// Gives a row even when no row of the table matches.
  final bool alwaysOneRow;

  /// Whether sorting by a measure moves a dimension with all its series, by
  /// the measure over all its rows. Otherwise each group is sorted by itself.
  final bool keepsDimensions;

  /// Whether the groups are parts of a whole. None can be negative, also one
  /// outside the top.
  final bool isWhole;

  /// The value axes, two at most.
  final List<ValueAxis> valueAxes;
}

/// The rows themselves, in the order of the table or sorted by a field.
final class RowQuery extends Query {
  const RowQuery({required super.fields, super.filters, required this.columns, this.sort});

  final List<String> columns;

  /// By a field's id.
  final QuerySort? sort;
}

/// The rows that have two numbers, as points, in the order of the table.
final class PointQuery extends Query {
  const PointQuery({required super.fields, super.filters, required this.x, required this.y, this.series});

  final String x;
  final String y;
  final String? series;
}

/// The number of values between edges. A bin has its lower edge and not its
/// upper one; the last bin has both.
final class BinQuery extends Query {
  const BinQuery({required super.fields, super.filters, required this.field, required this.edges});

  final String field;
  final List<double> edges;
}

/// The first days of these name the groups. Weeks start on Monday.
enum DateBucket { day, week, month, quarter }

final class Measure {
  const Measure({required this.id, required this.field, required this.aggregation});

  final String id;

  /// The field's id, or null to count rows.
  final String? field;
  final Aggregation aggregation;
}

final class QuerySort {
  const QuerySort({this.by, this.descending = false});

  final String? by;

  /// Null stays last.
  final bool descending;
}

/// Keeps the [count] dimensions with the highest value of [measure], and all
/// that share the last place. One without a value isn't kept.
final class TopGroups {
  const TopGroups(this.count, this.measure);

  final int count;
  final String measure;
}

/// The range of the values of [measures].
final class ValueAxis {
  const ValueAxis(this.measures, {this.fromZero = false, this.isStacked = false});

  final List<String> measures;
  final bool fromZero;

  /// Whether the series of a dimension are added up, positive and negative
  /// apart.
  final bool isStacked;
}

/// A slicer's pick from one field.
final class Filter {
  const Filter(this.field, this.pick, {this.isCompatible = true});

  final DataField field;
  final FilterPick pick;

  /// Whether the slicer belongs to the same source. If it doesn't, or its column
  /// isn't there, it filters nothing and the result names it.
  final bool isCompatible;
}

/// Values and bounds are of the field's type, or what `convertValue` makes them
/// of.
sealed class FilterPick {
  const FilterPick();
}

/// Nothing is filtered.
final class PickAll extends FilterPick {
  const PickAll();
}

/// No row passes.
final class PickNone extends FilterPick {
  const PickNone();
}

/// Rows with one of [values], where null is a missing value. Without
/// values nothing is filtered.
final class PickValues extends FilterPick {
  const PickValues(this.values);

  final Iterable<Object?> values;
}

/// Rows from [min] to [max], both included; a null bound is open. For an
/// instant the bounds are days in UTC. Rows without a value don't pass.
final class PickRange extends FilterPick {
  const PickRange(this.min, this.max);

  final Object? min;
  final Object? max;
}
