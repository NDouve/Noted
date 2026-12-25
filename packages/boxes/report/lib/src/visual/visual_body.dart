// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../chart/chart_view.dart';
import '../data/chart_query.dart';
import '../model/shown_value.dart' show shownNumber, unusableText;
import '../model/visual_data.dart';
import '../model/visual_query.dart';
import '../source/visual_state.dart';
import 'setup_controls.dart' show SetupButton;

/// The key of the line under the chart.
const Key visualStatusKey = ValueKey('visual-status');
const Key visualTitleKey = ValueKey('visual-title');

/// What the user can do about a state without a chart.
typedef VisualHelp = ({VoidCallback replace, VoidCallback setUp});

/// The title, the chart or why there is none, and the line that says where it
/// comes from: the same on the page, in Focus view and in a picture.
class VisualBody extends StatelessWidget {
  const VisualBody({
    super.key,
    required this.data,
    required this.state,
    this.help,
    this.button,
    this.isOffscreen = false,
    this.instead,
  });

  final VisualData data;

  /// Null until there is anything to say.
  final VisualState? state;

  /// Null where nothing can be changed.
  final VisualHelp? help;

  /// At the end of the line under the chart.
  final Widget? button;
  final bool isOffscreen;

  /// In place of the chart and of what [state] says.
  final Widget? instead;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
      final line = MediaQuery.textScalerOf(context).scale(type.small.fontSize!) * type.small.height!;
      // A box too small for all shows the chart.
      final height = constraints.maxHeight;
      final title = data.title.trim(), status = visualStatus(state);
      final hasTitle = title.isNotEmpty && height >= 5 * line;
      // Values that are left out are said in a smaller box too.
      final hasStatus = (status != null || button != null) && height >= (status?.hasProblem ?? false ? 4 : 6) * line;
      final state_ = state;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasTitle)
            Padding(
              padding: EdgeInsets.fromLTRB(metrics.space3, metrics.space2, metrics.space3, 0),
              child: Tooltip(
                message: title,
                excludeFromSemantics: true,
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    key: visualTitleKey,
                    style: type.bodyStrong,
                    maxLines: height >= 14 * line ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(height < 8 * line ? metrics.space1 : metrics.space3),
              child:
                  instead ??
                  switch (state_) {
                    null => const SizedBox.expand(),
                    final VisualReady ready => _ReadyChart(ready, isOffscreen: isOffscreen),
                    _ => VisualSentence(state_, help: help),
                  },
            ),
          ),
          if (hasStatus)
            _StatusLine(status: status, button: button, line: line, mostLines: height >= 12 * line ? 2 : 1),
        ],
      );
    },
  );
}

/// The parts of the line under a chart, all of it as [full], and whether some of
/// it [hasProblem]. Null when there is nothing to say.
({String short, String full, bool hasProblem})? visualStatus(VisualState? state) {
  final filters = switch (state) {
    VisualReady(:final filters) || NothingMatches(:final filters) => filters,
    _ => null,
  };
  if (filters == null) return null;
  final ready = state is VisualReady ? state : null, cut = ready?.result.topCut;
  String named(List<SlicerName> slicers) =>
      slicers.length == 1 ? '“${slicers.single.name}”' : '${slicers.length} chart filters';
  String all(List<SlicerName> slicers) => slicers.map((slicer) => '“${slicer.name}”').join(', ');
  final invalid = [
    for (final (:name, :count) in switch (state) {
      VisualReady(:final invalid) || NothingMatches(:final invalid) => invalid,
      _ => const <({String name, int count})>[],
    })
      unusableText(name, count),
  ];
  List<String> parts(String Function(List<SlicerName> slicers) name) => [
    ?ready?.sourceName,
    if (filters.active.isNotEmpty) 'Filtered by ${name(filters.active)}',
    if (filters.skipped.isNotEmpty) 'Not filtered by ${name(filters.skipped)}: no such column',
    if (filters.unreadable.isNotEmpty) 'Can\'t read ${name(filters.unreadable)}',
    if (cut != null && cut.kept < cut.of)
      'Top ${shownNumber(cut.kept.toDouble())} of ${shownNumber(cut.of.toDouble())}',
    ...invalid,
    ?ready?.sourceNote,
  ];
  final short = parts(named);
  if (short.isEmpty) return null;
  return (
    short: short.join(' · '),
    full: parts(all).join(' · '),
    hasProblem:
        filters.skipped.isNotEmpty || filters.unreadable.isNotEmpty || invalid.isNotEmpty || ready?.sourceNote != null,
  );
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.status, required this.button, required this.line, required this.mostLines});

  final ({String short, String full, bool hasProblem})? status;
  final Widget? button;
  final double line;
  final int mostLines;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final status = this.status;
    return Container(
      constraints: BoxConstraints(
        minHeight: button == null
            ? line + 2 * metrics.space1
            : math.max(metrics.controlSize, line + 2 * metrics.space1),
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      padding: EdgeInsetsDirectional.only(start: metrics.space3, end: metrics.space1),
      child: Row(
        children: [
          if (status != null && status.hasProblem) ...[
            Icon(Icons.warning_rounded, size: metrics.icon, color: scheme.error),
            SizedBox(width: metrics.space1),
          ],
          Expanded(
            child: status == null
                ? const SizedBox.shrink()
                : Tooltip(
                    // For what has no room.
                    message: status.full,
                    excludeFromSemantics: true,
                    child: Text(
                      status.short,
                      key: visualStatusKey,
                      semanticsLabel: status.full,
                      style: NotedTypography.of(context).small.copyWith(color: scheme.onSurfaceVariant),
                      maxLines: mostLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
          ?button,
        ],
      ),
    );
  }
}

/// The chart of a result. The question is made once for a result, since the
/// chart is arranged again for another one.
class _ReadyChart extends StatefulWidget {
  const _ReadyChart(this.ready, {required this.isOffscreen});

  final VisualReady ready;
  final bool isOffscreen;

  @override
  State<_ReadyChart> createState() => _ReadyChartState();
}

class _ReadyChartState extends State<_ReadyChart> {
  late ChartQuery _query = chartQuery(widget.ready.data);

  @override
  void didUpdateWidget(_ReadyChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.ready, now = widget.ready;
    if (!identical(before.result, now.result) || !before.data.asksTheSame(now.data)) _query = chartQuery(now.data);
  }

  @override
  Widget build(BuildContext context) => ChartView(
    query: _query,
    result: widget.ready.result,
    words: ChartWords(
      names: {
        for (final measure in widget.ready.data.chart.measures)
          if (measure.name case final name? when name.isNotEmpty) measure.id: name,
      },
    ),
    offscreen: widget.isOffscreen,
  );
}

/// Why there is no chart, in one sentence, and what can be done about it.
class VisualSentence extends StatelessWidget {
  const VisualSentence(this.state, {super.key, this.help});

  final VisualState state;
  final VisualHelp? help;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, help = this.help;
    final (advice, action) = _helpFor(state);
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              [?state.text, ?advice].join(' '),
              textAlign: TextAlign.center,
              style: NotedTypography.of(context).body.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (help != null)
              if (action case final action?)
                SetupButton(
                  key: ValueKey('visual-help-${action.name}'),
                  text: action == _Action.replace ? 'Pick another source' : 'Set up chart',
                  onPressed: action == _Action.replace ? help.replace : help.setUp,
                ),
          ],
        ),
      ),
    );
  }

  /// What nobody has to do anything for says when the chart comes back.
  static (String?, _Action?) _helpFor(VisualState state) => switch (state) {
    SourceGone() ||
    SourceEncrypted() ||
    SourceNotAllowed() ||
    SourceUnreadable() ||
    SourceDamaged() ||
    TooLarge() ||
    BadFile() => (null, _Action.replace),
    SourceOff() => ('Switch them on in Settings to see the chart.', _Action.replace),
    SourceSyncing() => ('The chart shows when it is here.', null),
    CannotDraw(isNewer: true) => ('Update Noted to see it.', null),
    FieldMissing() || CannotDraw() => (null, _Action.setUp),
    NothingMatches(:final filters) when filters.active.isNotEmpty => ('Pick something else in a chart filter.', null),
    NothingMatches() => ('The source has no rows.', _Action.replace),
    NoSource() || ReadingFailed() || Calculating() || VisualReady() => (null, null),
  };
}

enum _Action { replace, setUp }
