// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart' show PageBox, PageBoxState;

import '../data/data_field.dart';
import '../data/query.dart';
import '../data/query_run.dart';
import '../data/refusal.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';
import '../model/report_source.dart';
import '../model/slicer_data.dart';
import '../model/visual_codec.dart';
import '../model/visual_data.dart';
import 'page_source.dart';
import 'source_reader.dart';
import 'value_range.dart';
import 'visual_state.dart';

/// What one Slicer has to pick from. The choices are those of the whole source,
/// whatever other Slicers pick.
final class SlicerReader extends SourceReader<SlicerData, SlicerState> {
  SlicerReader(super.report);

  @override
  SlicerState blocked(VisualState why) => SlicerBlocked(why);

  @override
  VisualState? blockedBy(SlicerData data) => data.isNewer
      ? const CannotDraw.newer()
      : data.source == null
      ? const NoSource()
      : null;

  /// A file is read through the first Visual on the page that has it.
  @override
  ReportSource? targetOf(SlicerData data) {
    final source = data.source;
    if (source is! FileHashRef) return source;
    for (final box in report.boxes?.ofType(VisualCodec.id) ?? const <PageBox>[]) {
      if (box.data case VisualData(source: final FileRef file) when file.hash == source.hash) return file;
    }
    return null;
  }

  /// No Visual that can be read has the file. An encrypted one may have it, and
  /// nobody can tell, so the pick is taken for values of an encrypted source.
  @override
  VisualState get missing =>
      report.boxes?.ofType(VisualCodec.id).any((box) => box.state == PageBoxState.encrypted) ?? false
      ? const SourceEncrypted()
      : const SourceGone(isFile: true);

  @override
  Object questionOf(SlicerData data) => switch (data.field) {
    null => const (),
    DataField(:final name, :final nth, :final of, :final type) => (name, nth, of, type),
  };

  @override
  Future<SlicerState?> answer(
    SlicerData data,
    Object question,
    PageSource source,
    SourceTable table,
    RunToken run,
  ) async {
    final field = data.field;
    if (field == null) return const SlicerBlocked(CannotDraw('Pick a field.'));
    final column = field.columnIn(table);
    if (column == null) return SlicerBlocked(FieldMissing.of(field, table));
    report.queries++;
    final result = await runQuery(
      GroupQuery(
        fields: [field],
        dimension: field.id,
        measures: const [Measure(id: 'rows', field: null, aggregation: Aggregation.count)],
      ),
      TableSource(table),
      token: run,
      limits: report.limits,
    );
    if (result == null) return null;
    if (result.refusal case final refusal?) {
      if (refusal.code != NoteCode.tooLarge) return SlicerBlocked(stateOfRefusal(refusal));
      final range = await rangeOf(table, column, field, run);
      if (range == null) return null;
      return SlicerReady(data: data, sourceName: source.name, choices: null, min: range.min, max: range.max);
    }
    final values = [for (final [value, ...] in result.rows) ?value];
    return SlicerReady(
      data: data,
      sourceName: source.name,
      choices: [for (final [value, rows] in result.rows) (value: value, rows: (rows! as double).toInt())],
      min: values.firstOrNull,
      max: values.lastOrNull,
    );
  }

  @override
  SlicerState? renamed(SlicerState state, SlicerData data) => switch (state) {
    SlicerReady(data: final old, :final sourceName, :final choices, :final min, :final max)
        when !identical(old, data) =>
      SlicerReady(data: data, sourceName: sourceName, choices: choices, min: min, max: max),
    _ => null,
  };
}
