// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/chart_data.dart';
import 'package:noted_box_report/src/chart/chart_labels.dart';
import 'package:noted_box_report/src/chart/chart_look.dart';
import 'package:noted_box_report/src/chart/chart_view.dart';
import 'package:noted_box_report/src/chart/plot_layout.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'report_test_support.dart';

/// A chart of a small table: its question, and the answer of the real engine.
typedef Asked = ({ChartQuery query, QueryResult result});

const Measure sumOfV = Measure(id: 'm', field: 'v', aggregation: Aggregation.sum);
const Measure sumOfW = Measure(id: 'n', field: 'w', aggregation: Aggregation.sum);

/// Asks for [kind] over [rows] of `g` (the dimension, of type [by]), `s` (the
/// series), `v` and `w`; missing cells are null. Integers are written as such.
Future<Asked> ask(
  ChartKind kind,
  List<List<Object?>> rows, {
  FieldType by = FieldType.text,
  bool series = false,
  List<Measure> measures = const [sumOfV],
  bool stacked = false,
  DateBucket? bucket,
  QuerySort? sort,
  int? top,
  String? unit,
  String? unitOfW,
  List<String> columns = const [],
  List<String> names = const ['Region', 'Kind', 'Sales', 'Costs'],
}) async {
  final query = ChartQuery(
    kind: kind,
    fields: [
      DataField(id: 'g', name: names[0], type: by, unit: by.isNumeric ? unit : null),
      DataField(id: 's', name: names[1], type: FieldType.text),
      DataField(id: 'v', name: names[2], type: FieldType.number, unit: unit),
      DataField(id: 'w', name: names[3], type: FieldType.number, unit: unitOfW ?? unit),
    ],
    dimension: 'g',
    series: series ? 's' : null,
    measures: measures,
    isStacked: stacked,
    bucket: bucket,
    sort: sort,
    top: top == null ? null : TopGroups(top, measures.first.id),
    columns: columns,
    x: 'v',
    y: 'w',
  );
  final table = MemoryTable(names, [
    for (final row in rows)
      [
        for (var i = 0; i < 4; i++)
          switch (i < row.length ? row[i] : null) {
            final int number => number.toDouble(),
            final value => value,
          },
      ],
  ]);
  return (query: query, result: await answer(query.toQuery(), table));
}

final ThemeData lightTheme = notedThemeData(Brightness.light), darkTheme = notedThemeData(Brightness.dark);

ChartData dataOf(Asked asked, {ChartWords words = const ChartWords(), ReportLimits limits = const ReportLimits()}) =>
    ChartData.of(asked.query, asked.result, words: words, limits: limits);

/// The drawing of [asked] in [size], without its legend.
T plotOf<T extends PlotLayout>(
  Asked asked, {
  Size size = const Size(480, 300),
  double textScale = 1,
  ReportLimits limits = const ReportLimits(),
}) {
  final labels = ChartLabels();
  addTearDown(labels.dispose);
  final look = ChartLook.from(lightTheme, scaler: TextScaler.linear(textScale));
  return PlotLayout.of(dataOf(asked, limits: limits), size, look, labels) as T;
}

/// The label that says [text], or null.
PlacedLabel? labelOf(PlotLayout plot, String text) =>
    plot.labels.where((label) => label.painter.plainText == text).firstOrNull;

const Key chartKey = ValueKey('chart');

extension PumpChart on WidgetTester {
  /// Shows [asked] in [size], in the middle of a window with room around it.
  Future<void> pumpChart(
    Asked asked, {
    Size size = const Size(480, 300),
    Brightness brightness = Brightness.light,
    double textScale = 1,
    bool offscreen = false,
    ChartWords words = const ChartWords(),
    ReportLimits limits = const ReportLimits(),
    double around = 80,
  }) async {
    view.physicalSize = Size(size.width + 2 * around, size.height + 2 * around);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
    await pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: brightness == Brightness.light ? lightTheme : darkTheme,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: Center(
                child: SizedBox.fromSize(
                  key: chartKey,
                  size: size,
                  child: ChartView(
                    query: asked.query,
                    result: asked.result,
                    words: words,
                    limits: limits,
                    offscreen: offscreen,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pump();
  }
}

/// The fonts of the app.
Future<void> loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}
