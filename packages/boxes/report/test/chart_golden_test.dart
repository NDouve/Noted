// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_report/report_data.dart';

import 'chart_test_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

DataDate _day(int year, int month, [int day = 1]) => DataDate.of(year, month, day)!;

const List<(String, double, double)> _regions = [
  ('North', 182.4, 120.5),
  ('South', 96.2, 88),
  ('East', 141, 60.4),
  ('West', 64.8, 71.9),
  ('Central', 118.3, 92.7),
];

/// The charts, by the name of their picture.
final Map<String, (Size, Future<Asked> Function())> _charts = {
  'kpi': (
    const Size(240, 140),
    () => ask(ChartKind.kpi, [
      ['a', 'x', 1284.5],
    ], unit: '€'),
  ),
  'table': (
    const Size(420, 200),
    () => ask(
      ChartKind.table,
      [
        for (final (name, sales, costs) in _regions) [name, 'x', sales * 10, name == 'West' ? null : costs],
      ],
      measures: const [sumOfV, sumOfW],
      unit: '€',
    ),
  ),
  'column': (
    const Size(420, 260),
    () => ask(
      ChartKind.column,
      [
        for (final (name, sales, costs) in _regions) [name, 'x', sales, costs],
      ],
      measures: const [sumOfV, sumOfW],
      unit: '€',
    ),
  ),
  'column_stacked': (
    const Size(420, 260),
    () => ask(
      ChartKind.column,
      [
        for (final (i, (name, sales, costs)) in _regions.indexed) ...[
          [name, 'Online', sales],
          [name, 'Shops', costs],
          [name, 'Returns', i.isEven ? -costs / 3 : -12],
        ],
      ],
      series: true,
      stacked: true,
      unit: '€',
    ),
  ),
  'bar': (
    const Size(420, 240),
    () => ask(
      ChartKind.bar,
      [
        for (final (name, sales, _) in _regions) ['$name region', 'x', name == 'West' ? -sales : sales],
      ],
      sort: const QuerySort(by: 'm', descending: true),
      unit: '€',
    ),
  ),
  'line': (
    const Size(420, 260),
    () => ask(
      ChartKind.line,
      [
        for (var month = 0; month < 18; month++)
          for (final (i, name) in ['Paper', 'Ink', 'Pens'].indexed)
            [
              _day(2023 + (month + 7) ~/ 12, (month + 7) % 12 + 1),
              name,
              name == 'Ink' && (month == 6 || month == 7) ? null : 40 + 12 * i + 14 * math.sin(month / 2 + i) + month,
            ],
      ],
      by: FieldType.date,
      series: true,
      bucket: DateBucket.month,
      unit: 'kg',
    ),
  ),
  'area': (
    const Size(420, 220),
    () => ask(
      ChartKind.area,
      [
        for (var day = 0; day < 120; day++)
          [
            DataDate(_day(2024, 1).day + day),
            'x',
            20 + 9 * math.sin(day / 9) + day / 8,
          ],
      ],
      by: FieldType.date,
      unit: '°C',
    ),
  ),
  'pie': (
    const Size(420, 220),
    () => ask(ChartKind.pie, [
      for (final (name, sales, _) in _regions) [name, 'x', sales],
      ['Abroad', 'x', 14],
      ['Closed', 'x', 0],
    ], sort: const QuerySort(by: 'm', descending: true)),
  ),
  'donut': (
    const Size(300, 300),
    () => ask(ChartKind.donut, [
      for (final (name, sales, _) in _regions) [name, 'x', sales],
    ], unit: '€'),
  ),
  'scatter': (
    const Size(420, 260),
    () => ask(
      ChartKind.scatter,
      [
        for (var i = 0; i < 60; i++)
          [
            'g',
            i.isEven ? 'Oak' : 'Birch',
            4 + (i * 37 % 60) / 4,
            10 + (i * 37 % 60) / 3 + (i * 53 % 17) / 2 + (i.isEven ? 6 : 0),
          ],
      ],
      series: true,
      names: ['Tree', 'Kind', 'Age', 'Height'],
      unit: 'y',
      unitOfW: 'm',
    ),
  ),
};

void main() {
  setUpAll(loadFonts);
  final skip = !Platform.isLinux;

  for (final brightness in Brightness.values) {
    final look = brightness.name;
    for (final MapEntry(key: name, value: (size, make)) in _charts.entries) {
      testWidgets('$name, $look', (t) async {
        final asked = (await t.runAsync(make))!;
        await t.pumpChart(asked, size: size, brightness: brightness, around: 12);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/chart_${name}_$look.png'));
      }, skip: skip);
    }

    testWidgets('the details of a column, by keyboard, $look', (t) async {
      final asked = (await t.runAsync(_charts['column']!.$2))!;
      await t.pumpChart(asked, size: const Size(360, 220), brightness: brightness, around: 40);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      for (final key in [LogicalKeyboardKey.home, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowRight]) {
        await t.sendKeyEvent(key);
      }
      await t.pump();
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/chart_details_$look.png'));
    }, skip: skip);
  }

  // More series than colors: the second round has hatches, dashes and other
  // markers.
  for (final kind in [ChartKind.column, ChartKind.line]) {
    testWidgets('eight series, ${kind.name}', (t) async {
      final asked = (await t.runAsync(
        () => ask(
          kind,
          [
            for (final (g, name) in ['Spring', 'Summer', 'Autumn', 'Winter'].indexed)
              for (var s = 0; s < 8; s++) [name, 'Shop ${s + 1}', 20 + (s * 7 + g * 5) % 23 + s * 4],
          ],
          series: true,
          stacked: kind == ChartKind.column,
        ),
      ))!;
      await t.pumpChart(asked, size: const Size(420, 260), around: 12);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/chart_eight_${kind.name}.png'));
    }, skip: skip);
  }
}
