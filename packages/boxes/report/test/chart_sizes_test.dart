// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every kind of chart, in sizes from tiny to full screen, with data that is
// hard to draw: nothing overflows or throws, and no two labels are on each
// other.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/src/chart/chart_plot.dart';
import 'package:noted_box_report/src/chart/plot_layout.dart';

import 'chart_test_support.dart';

const String _long = 'Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft';

/// Rows of `g`, `s`, `v` and `w`, by what is awkward about them.
final Map<String, List<List<Object?>>> _awkward = {
  'plain': [
    for (final (i, name) in ['North', 'South', 'East', 'West'].indexed) [name, 'x', 10 + i * 7, 3 + i],
  ],
  'one row': [
    ['Only', 'x', 5, 5],
  ],
  'all equal': [
    for (final name in ['a', 'b', 'c']) [name, 'x', 7, 7],
  ],
  'long, right-to-left and missing names': [
    [_long, _long, 12, 1],
    ['مرحبا بالعالم من فريق المبيعات', 'שלום', 8, 2],
    ['', '', 3, 9],
    [null, null, 4, 3],
    ['two\nlines\tand a tab', 'z', 6, 5],
  ],
  'values that are missing': [
    ['a', 'x', null, null],
    ['b', 'x', 4, 2],
    ['c', 'x', null, 1],
  ],
  'no value at all': [
    ['a', 'x', null, null],
    ['b', 'y', null, null],
  ],
  'zeros': [
    ['a', 'x', 0, 0],
    ['b', 'x', 0, 0],
  ],
  'very large, of both signs': [
    ['a', 'x', 1.7e308, -1.7e308],
    ['b', 'x', -1.7e308, 1.7e308],
  ],
  'very small': [
    ['a', 'x', 5e-324, 1e-300],
    ['b', 'x', 3e-310, 2e-300],
  ],
  'large and close together': [
    ['a', 'x', 9007199254740990, 1],
    ['b', 'x', 9007199254740991, 2],
  ],
  'negative': [
    ['a', 'x', -3, -30000],
    ['b', 'x', -1200.5, -1],
  ],
  'a thousand names in thirty series': [
    for (var i = 0; i < 1000; i++) ['Category $i', 'Series ${i % 30}', (i * 37 % 101) - 20, i],
  ],
};

const List<Size> _sizes = [
  Size(120, 80),
  Size(80, 40),
  Size(120, 420),
  Size(300, 180),
  Size(360, 640),
  Size(900, 110),
  Size(1600, 900),
];

const List<ChartKind> _kinds = [
  ChartKind.kpi,
  ChartKind.table,
  ChartKind.column,
  ChartKind.bar,
  ChartKind.line,
  ChartKind.area,
  ChartKind.pie,
  ChartKind.donut,
  ChartKind.scatter,
];

/// The corners of a label as it is painted.
Path _outline(PlacedLabel label) {
  final size = label.painter.size;
  // The room that a line leaves above and below its letters may touch.
  final box = Path()
    ..addRect((label.isTurned ? Offset(-size.width, -size.height / 2) & size : Offset.zero & size).deflate(1.5));
  final turn = Matrix4.translationValues(label.at.dx, label.at.dy, 0);
  if (label.isTurned) turn.rotateZ(-PlacedLabel.angle);
  return box.transform(turn.storage);
}

void _expectApart(List<PlacedLabel> labels, Size size, String reason) {
  final outlines = [for (final label in labels) _outline(label)];
  final bounds = [for (final outline in outlines) outline.getBounds()];
  final area = (Offset.zero & size).inflate(1);
  for (var i = 0; i < labels.length; i++) {
    final text = labels[i].painter.plainText;
    expect(
      bounds[i].left >= area.left &&
          bounds[i].right <= area.right &&
          bounds[i].top >= area.top &&
          bounds[i].bottom <= area.bottom,
      isTrue,
      reason: '"$text" at ${bounds[i]} is outside $size, $reason',
    );
    for (var other = i + 1; other < labels.length; other++) {
      if (!bounds[i].overlaps(bounds[other])) continue;
      final both = Path.combine(PathOperation.intersect, outlines[i], outlines[other]).getBounds();
      expect(both.isEmpty, isTrue, reason: '"$text" is on "${labels[other].painter.plainText}", $reason');
    }
  }
}

void main() {
  setUpAll(loadFonts);

  for (final kind in _kinds) {
    for (final hasSeries in [
      false,
      if (kind != ChartKind.kpi && kind != ChartKind.pie && kind != ChartKind.donut) true,
    ]) {
      testWidgets('${kind.name}${hasSeries ? ' with series' : ''} fits in every size', (t) async {
        for (final MapEntry(key: name, value: rows) in _awkward.entries) {
          final asked = (await t.runAsync(
            () => ask(kind, rows, series: hasSeries, stacked: hasSeries && rows.length.isEven, unit: 'kg per $_long'),
          ))!;
          for (final size in _sizes) {
            for (final textScale in [1.0, 2.0]) {
              for (final offscreen in [false, true]) {
                final reason = '$name, $size, text at $textScale, offscreen: $offscreen';
                await t.pumpChart(asked, size: size, textScale: textScale, offscreen: offscreen);
                expect(t.takeException(), isNull, reason: reason);
                expect(t.getSize(find.byKey(chartKey)), size, reason: reason);
                final plot = find.byType(ChartPlot);
                if (plot.evaluate().isEmpty) continue;
                final layout = t.state<ChartPlotState>(plot).plot;
                _expectApart(layout.labels, layout.size, reason);
              }
            }
          }
        }
      });
    }
  }

  testWidgets('the names of bars are apart at every height', (t) async {
    // In large text the last name of many bars is moved up to fit.
    for (final (count, textScale) in [(5, 1.0), (30, 1.0), (56, 2.0), (56, 3.0), (59, 3.0)]) {
      final asked = (await t.runAsync(
        () => ask(ChartKind.bar, [
          for (var i = 0; i < count; i++) ['Name $i', 'x', i],
        ]),
      ))!;
      for (var height = 20.0; height <= 240; height += 4) {
        final size = Size(300, height);
        await t.pumpChart(asked, size: size, textScale: textScale);
        final layout = t.state<ChartPlotState>(find.byType(ChartPlot)).plot;
        _expectApart(layout.labels, layout.size, '$count bars, $size, text at $textScale');
      }
    }
  });

  for (final (type, rows) in [
    (
      FieldType.date,
      [
        for (final (i, day) in [0, 1, 40, 41, 400, 5000].indexed) [DataDate(day), 'x', i, i],
        [null, 'x', 3, 3],
      ],
    ),
    (
      FieldType.datetime,
      [
        for (final (i, text) in ['2024-02-28T23:59:59Z', '2024-02-29T00:00:01Z', '2024-02-29T07:30:00Z'].indexed)
          [DataTime.parse(text), 'x', i, i],
      ],
    ),
    (
      FieldType.number,
      [
        for (final (i, x) in [-1e300, 0.0, 1e-9, 1e300].indexed) [x, 'x', i, i],
        [null, 'x', 3, 3],
      ],
    ),
  ]) {
    testWidgets('lines and columns over a ${type.name} fit in every size', (t) async {
      for (final kind in [ChartKind.line, ChartKind.area, ChartKind.column, ChartKind.bar]) {
        for (var count = 1; count <= rows.length; count++) {
          final asked = (await t.runAsync(() => ask(kind, rows.sublist(rows.length - count), by: type)))!;
          for (final size in _sizes) {
            for (final textScale in [1.0, 2.0]) {
              final reason = '${kind.name}, the last $count, $size, text at $textScale';
              await t.pumpChart(asked, size: size, textScale: textScale);
              expect(t.takeException(), isNull, reason: reason);
              final layout = t.state<ChartPlotState>(find.byType(ChartPlot)).plot;
              _expectApart(layout.labels, layout.size, reason);
            }
          }
        }
      }
    });
  }
}
