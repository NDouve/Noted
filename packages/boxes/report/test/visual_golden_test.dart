// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

@TestOn('linux || windows')
library;

import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'visual_ui_support.dart';

const List<List<Object?>> _sales = [
  ['Region', 'Quarter', 'Sales', 'Costs'],
  ['North', 'Q1', 1200, 700],
  ['North', 'Q2', 1500, 800],
  ['South', 'Q1', 900, 650],
  ['South', 'Q2', 1100, 600],
  ['East', 'Q1', 400, 350],
  ['East', 'Q2', 650, 300],
];

final Map<String, Object?> _chart = {
  'v': 1,
  'title': 'Sales by region',
  'source': mainSheet,
  'fields': [
    {'id': 'r', 'name': 'Region', 'type': 'text'},
    {'id': 'q', 'name': 'Quarter', 'type': 'text'},
    {'id': 's', 'name': 'Sales', 'type': 'integer', 'unit': 'kg'},
    {'id': 'c', 'name': 'Costs', 'type': 'integer'},
  ],
  'chart': {
    'kind': 'column',
    'dimension': 'r',
    'series': 'q',
    'measures': [
      {'id': 'm', 'field': 's', 'aggregation': 'sum'},
    ],
  },
};

void main() {
  setUpAll(loadUiFonts);

  // Text is drawn differently on each system, so the pictures are compared on
  // Linux only, as in the other packages. Elsewhere the page is still laid out.
  Future<void> expectGolden(String name) async {
    expect(find.byType(MaterialApp), findsOneWidget);
    if (Platform.isLinux) await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/visual_$name.png'));
  }

  List<BoxRecord> page([Map<String, Object?>? data]) => [
    placed(visual('v', data ?? _chart)),
    sheetAt(_sales),
    placed(slicer('f', regionSlicer(values(['North', 'South']), title: 'Region')), const Bounds(560, 40, 200, 100)),
  ];

  for (final brightness in Brightness.values) {
    final look = brightness.name;

    testWidgets('a chart on the page, $look', (t) async {
      final w = VisualWorld(t, page());
      await w.pump(brightness: brightness);
      await expectGolden('page_$look');
    });

    testWidgets('what an empty one offers, $look', (t) async {
      final w = VisualWorld(t, [
        ...page({'v': 1}),
        sheetAt(regions, id: 's2', y: 700),
      ], files: PageFiles());
      await w.pump(brightness: brightness);
      await expectGolden('empty_$look');
    });

    testWidgets('a source that is gone, $look', (t) async {
      final w = VisualWorld(t, page().take(1).toList());
      await w.pump(brightness: brightness);
      await expectGolden('gone_$look');
    });

    testWidgets('the setup beside the chart, $look', (t) async {
      final w = VisualWorld(t, page());
      await w.pump(brightness: brightness, window: const Size(1100, 1500));
      await w.enter();
      await expectGolden('setup_$look');
    });

    testWidgets('the setup on a phone, $look', (t) async {
      final w = VisualWorld(t, page());
      await w.pump(brightness: brightness, window: const Size(390, 800), touch: true);
      await w.enter();
      await expectGolden('phone_$look');
    });
  }

  testWidgets('the setup on a phone, with text at 200%', (t) async {
    final w = VisualWorld(t, page());
    await w.pump(window: const Size(390, 800), touch: true, textScale: 2);
    await w.enter();
    await expectGolden('phone_large');
    await t.ensureVisible(w.control('dimension'));
    await w.settle();
    await expectGolden('phone_large_fields');
  });

  for (final (name, scale) in [('', 1.0), ('_large', 2.0)]) {
    testWidgets('small boxes, down to the smallest, with text at ${scale * 100}%', (t) async {
      final w = VisualWorld(t, [
        for (final (i, at) in const [
          Bounds(20, 20, 360, 260),
          Bounds(400, 20, 300, 200),
          Bounds(720, 20, 220, 160),
          Bounds(400, 240, 160, 110),
          Bounds(580, 240, 100, 70),
          Bounds(700, 240, 60, 24),
        ].indexed)
          placed(visual('v$i', _chart), at),
        sheetAt(_sales),
      ]);
      await w.pump(textScale: scale);
      expect(t.takeException(), isNull);
      await expectGolden('small$name');
    });
  }

  testWidgets('the setup beside the chart, with text at 200%', (t) async {
    final w = VisualWorld(t, page());
    await w.pump(window: const Size(1100, 1500), textScale: 2);
    await w.enter();
    await expectGolden('setup_large');
  });

  testWidgets('a chart on the page and what an empty one offers, with text at 200%', (t) async {
    final w = VisualWorld(t, [
      ...page(),
      placed(visual('e', {'v': 1}), const Bounds(560, 160, 400, 360)),
    ]);
    await w.pump(textScale: 2);
    await expectGolden('page_large');
  });
}
