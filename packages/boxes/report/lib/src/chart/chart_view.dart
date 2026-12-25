// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';

import '../data/chart_query.dart';
import '../data/query_result.dart';
import '../data/refusal.dart';
import '../data/report_limits.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_look.dart';
import 'chart_number.dart';
import 'chart_plot.dart';
import 'chart_table.dart';

export 'chart_data.dart' show ChartWords, canDraw;
export 'chart_format.dart' show ValueFormat, chartValueText;

/// The answer to [query] as the chart it asks for, in the room it is given.
///
/// It works the drawing out again when [query] or [result] is another object,
/// so both are kept by the caller.
class ChartView extends StatefulWidget {
  const ChartView({
    super.key,
    required this.query,
    required this.result,
    this.words = const ChartWords(),
    this.limits = const ReportLimits(),
    this.offscreen = false,
  });

  final ChartQuery query;
  final QueryResult result;
  final ChartWords words;
  final ReportLimits limits;

  /// Whether it is drawn for a picture: without a pointer or focus, and with
  /// a line that counts what doesn't fit.
  final bool offscreen;

  /// Why nothing can be drawn, or null.
  static String? whyNot(ChartQuery query, QueryResult result) {
    if (result.refusal case final refusal?) return refusal.sentence;
    if (!canDraw(query.kind)) return 'Noted can\'t draw this kind of chart yet.';
    if (result.notes.contains(NoteCode.negativePie)) return 'A pie can\'t show values below zero.';
    if (result.rows.isEmpty && query.kind != ChartKind.kpi) return 'Nothing to show.';
    if (result.notes.contains(NoteCode.zeroPieTotal)) {
      return result.rows.every((row) => row.last == null)
          ? 'No group has a value, so there are no slices.'
          : 'No value is above zero, so there are no slices.';
    }
    return null;
  }

  @override
  State<ChartView> createState() => _ChartViewState();
}

class _ChartViewState extends State<ChartView> {
  ChartData? _data;
  ChartTableData? _table;

  @override
  void didUpdateWidget(ChartView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.query, widget.query) &&
        identical(oldWidget.result, widget.result) &&
        oldWidget.words == widget.words &&
        identical(oldWidget.limits, widget.limits)) {
      return;
    }
    _data = _table = null;
  }

  @override
  Widget build(BuildContext context) {
    final ChartView(:query, :result, :words, :limits, :offscreen) = widget;
    // So a text has the width it was measured with.
    return DefaultTextStyle(style: ChartLook.of(context).small, child: _chart(query, result, words, limits, offscreen));
  }

  Widget _chart(ChartQuery query, QueryResult result, ChartWords words, ReportLimits limits, bool offscreen) {
    if (ChartView.whyNot(query, result) case final sentence?) return _Sentence(sentence);
    return switch (query.kind) {
      ChartKind.kpi => ChartNumber(query: query, result: result, words: words),
      ChartKind.table => ChartTable(
        _table ??= ChartTableData(query, result, words: words, limits: limits),
        offscreen: offscreen,
      ),
      _ => ChartPlot(
        _data ??= ChartData.of(query, result, words: words, limits: limits),
        offscreen: offscreen,
      ),
    };
  }
}

class _Sentence extends StatelessWidget {
  const _Sentence(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => Semantics(
        container: true,
        label: text,
        excludeSemantics: true,
        child: Center(
          child: Text(
            text,
            style: look.small,
            textAlign: TextAlign.center,
            textDirection: directionOf(text),
            maxLines: (constraints.maxHeight / look.line).floor().clamp(1, 20),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}
