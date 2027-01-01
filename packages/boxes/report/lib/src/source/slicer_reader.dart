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
  SlicerReader(super.report, {this.isConflicted});

  /// Whether the box with an id has another version waiting. The page's boxes
  /// don't say it; null counts none as conflicted.
  final bool Function(String boxId)? isConflicted;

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

  /// No Visual that can be read has the file. When only an encrypted one can have
  /// it, the pick is taken for values of an encrypted source. That clears it for
  /// good, so not while a Visual that isn't encrypted may have the file.
  @override
  VisualState get missing {
    final visuals = report.boxes?.ofType(VisualCodec.id) ?? const <PageBox>[];
    return visuals.any((box) => box.state == PageBoxState.encrypted) && !visuals.any(_mayHaveFile)
        ? const SourceEncrypted()
        : const SourceGone(isFile: true);
  }

  /// Whether the page has a Visual that isn't fully seen here, so that nobody can
  /// say that no Visual has a source.
  bool get hasUnreadVisual {
    bool isNewer(PageBox box) => switch (box.data) {
      VisualData(:final isNewer) => isNewer,
      _ => false,
    };
    return (report.boxes?.ofType(VisualCodec.id) ?? const <PageBox>[]).any(
      (box) => box.state == PageBoxState.encrypted || _mayHaveFile(box) || isNewer(box),
    );
  }

  /// Whether [box] can have a file that isn't seen here.
  bool _mayHaveFile(PageBox box) => switch (box.state) {
    PageBoxState.off || PageBoxState.unreadable || PageBoxState.notAllowed => true,
    PageBoxState.live =>
      (isConflicted?.call(box.id) ?? false) ||
          switch (box.data) {
            VisualData(isNewer: true, source: null) => true,
            _ => false,
          },
    PageBoxState.encrypted || PageBoxState.gone => false,
  };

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
      return SlicerReady(
        data: data,
        sourceName: sourceNameIn(data, source.name),
        choices: null,
        min: range.min,
        max: range.max,
      );
    }
    final values = [for (final [value, ...] in result.rows) ?value];
    return SlicerReady(
      data: data,
      sourceName: sourceNameIn(data, source.name),
      choices: [for (final [value, rows] in result.rows) (value: value, rows: (rows! as double).toInt())],
      min: values.firstOrNull,
      max: values.lastOrNull,
    );
  }

  @override
  SlicerState? renamed(SlicerState state, SlicerData data) {
    if (state is! SlicerReady) return null;
    final name = sourceNameIn(data, state.sourceName);
    if (identical(state.data, data) && name == state.sourceName) return null;
    return SlicerReady(data: data, sourceName: name, choices: state.choices, min: state.min, max: state.max);
  }
}
