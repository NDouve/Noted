// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:noted_canvas/noted_canvas.dart';

import '../chart/chart_data.dart' show canDraw;
import '../data/chart_query.dart';
import '../data/query.dart';
import '../data/query_run.dart';
import '../data/refusal.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';
import '../model/json_value.dart' show jsonEquals;
import '../model/report_source.dart';
import '../model/slicer_codec.dart';
import '../model/slicer_data.dart';
import '../model/visual_data.dart';
import '../model/visual_query.dart';
import 'page_report.dart';
import 'page_source.dart';
import 'source_reader.dart';
import 'value_range.dart';
import 'visual_state.dart';

/// What one Visual shows: its source, filtered by the Slicers of the page and
/// summed up.
final class VisualReader extends SourceReader<VisualData, VisualState> {
  VisualReader(super.report, {this.isDrawn = canDraw});

  /// Whether a kind is drawn by this version. Another one isn't worked out.
  final bool Function(ChartKind kind) isDrawn;

  @override
  VisualState blocked(VisualState why) => why;

  @override
  VisualState? blockedBy(VisualData data) => data.isNewer
      ? const CannotDraw.newer()
      : data.source == null
      ? const NoSource()
      : null;

  @override
  ReportSource? targetOf(VisualData data) => data.source;

  @override
  VisualState get missing => const NoSource();

  @override
  Object questionOf(VisualData data) => _Question(data, _slicersOf(data));

  /// The Slicers on the page that filter [data], and those nobody can read here.
  /// One on another source, or of a type the page disallows, is neither.
  _Slicers _slicersOf(VisualData data) {
    final used = <(String, SlicerData, Filter)>[], unreadable = <SlicerName>[];
    for (final box in report.boxes?.ofType(SlicerCodec.id) ?? const <PageBox>[]) {
      switch (box.state) {
        case PageBoxState.gone || PageBoxState.notAllowed:
          break;
        case PageBoxState.live:
          final slicer = box.data;
          if (slicer is! SlicerData) break;
          if (slicer.source != null && !sameSource(slicer.source, data.source)) break;
          final filter = slicer.filter;
          if (slicer.isNewer || (filter == null && slicer.field != null)) {
            unreadable.add((id: box.id, name: slicer.name));
          } else if (filter != null && slicer.source != null && slicer.isFiltering) {
            used.add((box.id, slicer, filter));
          }
        case PageBoxState.encrypted || PageBoxState.off || PageBoxState.unreadable:
          unreadable.add((id: box.id, name: box.title));
      }
    }
    return (used: used, unreadable: unreadable);
  }

  @override
  Future<VisualState?> answer(
    VisualData data,
    Object question,
    PageSource source,
    SourceTable table,
    RunToken run,
  ) async {
    final slicers = (question as _Question).slicers;
    for (final id in usedFields(data)) {
      final field = data.field(id);
      if (field == null) return const CannotDraw('The chart shows a field that it doesn\'t have.');
      if (field.columnIn(table) == null) return FieldMissing.of(field, table);
    }
    // Only now: the stored rows stay for it, and those of a source that can't be
    // read any more mustn't.
    if (data.chart.kind case final kind? when !isDrawn(kind)) return const CannotDraw.notYet();
    List<double> bins = const [];
    if (data.chart.kind == ChartKind.histogram && data.chart.bins.isEmpty) {
      final field = data.field(data.chart.x);
      if (field != null && field.type.isNumeric) {
        final range = await rangeOf(table, field.columnIn(table)!, field, run);
        if (range == null) return null;
        final (:min, :max) = range;
        if (min == null) return NothingMatches(_filters(slicers, const {}));
        bins = binEdges(min as double, max! as double);
      }
    }
    final query = chartQuery(data, filters: [for (final (_, _, filter) in slicers.used) filter], bins: bins).toQuery();
    report.queries++;
    final result = await runQuery(query, TableSource(table), token: run, limits: report.limits);
    if (result == null) return null;
    if (result.refusal case final refusal?) return stateOfRefusal(refusal);
    final filters = _filters(slicers, {
      for (final (id, _, filter) in slicers.used)
        if (result.ignoredFilters.contains(filter)) id,
    });
    if (result.notes.contains(NoteCode.emptyResult)) return NothingMatches(filters, invalid: invalidOf(result));
    if (result.notes.contains(NoteCode.negativePie)) {
      return const CannotDraw('A value is below zero, so it has no slice. Pick another chart.');
    }
    if (result.notes.contains(NoteCode.zeroPieTotal)) return const CannotDraw('The values add up to zero.');
    return VisualReady(
      data: data,
      result: result,
      sourceName: sourceNameIn(data, source.name),
      filters: filters,
      sourceNote: source.note,
    );
  }

  static VisualFilters _filters(_Slicers slicers, Set<String> skipped) => VisualFilters(
    active: [
      for (final (id, slicer, _) in slicers.used)
        if (!skipped.contains(id)) (id: id, name: slicer.name),
    ],
    skipped: [
      for (final (id, slicer, _) in slicers.used)
        if (skipped.contains(id)) (id: id, name: slicer.name),
    ],
    unreadable: slicers.unreadable,
  );

  @override
  VisualState? renamed(VisualState state, VisualData data) {
    VisualFilters now(VisualFilters old) => _filters(_slicersOf(data), {for (final (:id, name: _) in old.skipped) id});
    switch (state) {
      case VisualReady(:final result, :final sourceName, :final sourceNote):
        final filters = now(state.filters);
        if (identical(state.data, data) && filters == state.filters) return null;
        return VisualReady(
          data: data,
          result: result,
          sourceName: sourceNameIn(data, sourceName),
          filters: filters,
          sourceNote: sourceNote,
        );
      case NothingMatches(:final invalid):
        final filters = now(state.filters);
        return filters == state.filters ? null : NothingMatches(filters, invalid: invalid);
      default:
        return null;
    }
  }
}

typedef _Slicers = ({List<(String, SlicerData, Filter)> used, List<SlicerName> unreadable});

/// What the result of a Visual depends on, its source aside. Titles don't
/// matter.
final class _Question {
  _Question(this.data, this.slicers);

  final VisualData data;
  final _Slicers slicers;

  @override
  bool operator ==(Object other) =>
      other is _Question &&
      data.asksTheSame(other.data) &&
      slicers.used.length == other.slicers.used.length &&
      slicers.used.indexed.every((entry) {
        final (id, slicer, _) = entry.$2;
        final (otherId, otherSlicer, _) = other.slicers.used[entry.$1];
        return id == otherId &&
            jsonEquals(slicer.json['field'], otherSlicer.json['field']) &&
            jsonEquals(slicer.json['pick'], otherSlicer.json['pick']);
      });

  @override
  int get hashCode => slicers.used.length;
}

/// What a Visual shows once it is worked out, for an export: a [VisualReady], or
/// why there is no chart. [boxes] is the page it is on.
Future<VisualState> resultFor(VisualData data, PageBoxes? boxes, AttachmentStore? attachments) async {
  final report = boxes == null ? PageReport.withoutPage() : PageReport.of(boxes);
  final reader = VisualReader(report), done = Completer<VisualState>();
  void check() {
    final state = reader.settled;
    if (state != null && !done.isCompleted) done.complete(state);
  }

  reader
    ..addListener(check)
    ..show(data, attachments: attachments);
  check();
  try {
    return await done.future;
  } finally {
    reader.dispose();
  }
}
