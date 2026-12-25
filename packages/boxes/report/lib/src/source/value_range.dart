// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import '../data/data_field.dart';
import '../data/data_value.dart';
import '../data/refusal.dart';
import '../data/report_limits.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';

/// The lowest and the highest value of [field] in [column], both null without
/// values. Null when the run was cancelled.
Future<({Object? min, Object? max})?> rangeOf(SourceTable table, int column, DataField field, RunToken run) async {
  Object? min, max;
  for (var row = 0; row < table.rowCount; row++) {
    if (row > 0 && row % ReportLimits.rowsPerSlice == 0 && !await run.pause()) return null;
    run.work++;
    final value = convertValue(field.type, table.valueAt(row, column));
    if (value == null || value is DataFault) continue;
    if (min == null || compareValues(value, min) < 0) min = value;
    if (max == null || compareValues(value, max) > 0) max = value;
  }
  return (min: min, max: max);
}

/// About ten bins with round edges from [min] to [max].
List<double> binEdges(double min, double max) {
  final span = max - min;
  if (!span.isFinite) throw const ReportRefusal.query('The numbers are too far apart for bins.');
  if (span == 0) return [min - 0.5, min + 0.5];
  final power = math.pow(10, (math.log(span / 10) / math.ln10).floor()).toDouble();
  final share = span / 10 / power;
  final step = power * (share <= 1 ? 1 : (share <= 2 ? 2 : (share <= 5 ? 5 : 10)));
  // Without the digits that adding a step such as 0.1 leaves behind.
  double edge(int i) => double.parse((((min / step).floorToDouble() + i) * step).toStringAsPrecision(12));
  final edges = [edge(0)];
  while (edges.last < max && edges.length < 20) {
    edges.add(edge(edges.length));
  }
  // Numbers whose difference is lost in their size.
  final isUsable =
      edges.first <= min && edges.last >= max && edges.indexed.every((e) => e.$1 == 0 || e.$2 > edges[e.$1 - 1]);
  return isUsable ? edges : [min, max];
}
