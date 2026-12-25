// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

/// Tools of a workshop, with a value of every type and one that doesn't fit.
final CollectionData _tools = box(
  {
    'r1': {
      'name': 'Jigsaw',
      'power': 650,
      'kind': 'saw',
      'bought': '2024-03-02',
      'lent': false,
      'manual': 'https://example.com/jigsaw',
      'place': {'page': pageA, 'title': 'Garage'},
      'tags': ['wood', 'cord'],
    },
    'r2': {
      'name': 'Cordless drill, with two batteries and a case',
      'power': {'text': 'about 18 V'},
      'kind': 'drill',
      'bought': '2025-11-20',
      'lent': true,
      'tags': ['wood', 'metal'],
    },
    'r3': {'name': 'Work lamp', 'power': 12.5, 'kind': 'lamp', 'lent': false},
    'r4': {'name': 'Clamp', 'bought': '2019-01-01'},
  },
  fields: [
    {'id': 'name', 'name': 'Tool', 'type': 'text'},
    {'id': 'power', 'name': 'Power', 'type': 'number', 'unit': 'W'},
    {
      'id': 'kind',
      'name': 'Kind',
      'type': 'choice',
      'options': [
        {'id': 'saw', 'name': 'Saw'},
        {'id': 'drill', 'name': 'Drill'},
        {'id': 'lamp', 'name': 'Lamp'},
      ],
    },
    {'id': 'bought', 'name': 'Bought', 'type': 'date'},
    {'id': 'lent', 'name': 'Lent', 'type': 'checkbox'},
    {
      'id': 'tags',
      'name': 'For',
      'type': 'choices',
      'options': [
        {'id': 'wood', 'name': 'Wood'},
        {'id': 'metal', 'name': 'Metal'},
        {'id': 'cord', 'name': 'Has a cord'},
      ],
    },
    {'id': 'manual', 'name': 'Manual', 'type': 'url'},
    {'id': 'place', 'name': 'Kept in', 'type': 'page'},
  ],
  view: {
    'fields': [
      {'id': 'name', 'width': 160},
      {'id': 'power', 'width': 110},
      {'id': 'kind', 'width': 100},
      {'id': 'bought', 'width': 100},
      {'id': 'lent', 'width': 80},
    ],
    'sort': [
      {'field': 'lent', 'desc': true},
    ],
  },
);

Future<void> _loadFonts() async {
  final loader = FontLoader('Inter');
  for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    final file = File('../../../app/assets/fonts/Inter/Inter-$weight.ttf');
    if (!file.existsSync()) return;
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
}

void main() {
  setUpAll(_loadFonts);
  final skip = !Platform.isLinux;

  Future<void> matches(String name) =>
      expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/collection_$name.png'));

  for (final brightness in Brightness.values) {
    final look = brightness.name;

    Future<CollectionWorld> open(
      WidgetTester t,
      CollectionData data, {
      Size size = const Size(880, 230),
      Size window = const Size(960, 330),
      bool touch = false,
    }) async {
      final w = CollectionWorld(t, data, size: size);
      await w.pump(window: window, brightness: brightness, field: false, touch: touch);
      return w;
    }

    testWidgets('idle, $look', (t) async {
      await open(t, _tools);
      await matches('idle_$look');
    }, skip: skip);

    testWidgets('a range, with a refusal, $look', (t) async {
      final w = await open(t, _tools);
      await w.click('r1', 'bought');
      await w.type('1/2/26');
      await w.enter();
      await w.key(LogicalKeyboardKey.escape);
      await w.click('r1', 'power');
      await w.key(LogicalKeyboardKey.arrowRight, shift: true);
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      await w.key(LogicalKeyboardKey.arrowUp, alt: true);
      await matches('active_$look');
    }, skip: skip);

    testWidgets('a choice being picked, $look', (t) async {
      final w = await open(t, _tools);
      await w.click('r1', 'kind');
      await w.type('l');
      await matches('choice_$look');
    }, skip: skip);

    testWidgets('a new box, $look', (t) async {
      final w = await open(t, codec.create(), size: const Size(640, 200));
      w.c.select(w.id);
      await t.pump();
      await matches('new_$look');
    }, skip: skip);

    testWidgets('on a phone, $look', (t) async {
      final w = await open(t, _tools, size: const Size(330, 320), window: const Size(370, 420), touch: true);
      await t.tapAt(w.place('r1', 'power'));
      await t.pump(const Duration(milliseconds: 400));
      await t.pump();
      await matches('phone_$look');
    }, skip: skip);
  }
}
