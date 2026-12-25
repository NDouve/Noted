// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/table_selection.dart';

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

/// [_tools] with a filter, one rule of which no longer fits.
final CollectionData _filtered = changed(
  on(_tools).setFilter(
    'v',
    const CollectionFilter(
      match: CollectionFilter.matchAny,
      rules: [
        CollectionRule('power', 'ge', value: 12),
        CollectionRule('name', 'before', value: '2026-01-01'),
        CollectionRule('kind', 'anyOf', value: ['saw', 'lamp']),
      ],
    ),
  ),
).data;

/// [_tools] as cards by their kind.
final CollectionData _cards = () {
  final two = changed(on(_tools).commitText('r3', 'kind', 'Saw')).data;
  final added = changed(on(two).addView('Cards', CollectionViewKind.cards));
  return changed(on(changed(on(added.data).setGroup(added.item!, 'kind')).data).deleteView('v')).data;
}();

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
      final w = await open(t, codec.create(), size: newCollectionBoxSize, window: const Size(700, 420));
      w.c.select(w.id);
      await t.pump();
      await matches('new_$look');
    }, skip: skip);

    testWidgets('a new box on a phone, $look', (t) async {
      await open(t, codec.create(), size: const Size(330, 480), window: const Size(370, 520), touch: true);
      await matches('new_phone_$look');
    }, skip: skip);

    testWidgets('cards in groups, $look', (t) async {
      final w = await open(t, _cards, size: const Size(700, 520), window: const Size(760, 580));
      await w.clickAt(t.getCenter(find.byKey(const ValueKey('collection-card-r1'))), buttons: kSecondaryButton);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await matches('cards_$look');
    }, skip: skip);

    testWidgets('cards on a phone, and their groups, $look', (t) async {
      final w = await open(t, _cards, size: const Size(330, 420), window: const Size(370, 480), touch: true);
      await matches('cards_phone_$look');
      await t.tap(find.byKey(const ValueKey('collection-card-r1')));
      await w.settle();
      await w.key(LogicalKeyboardKey.escape);
      await w.run(CollectionTool.group);
      await matches('cards_group_$look');
    }, skip: skip);

    testWidgets('on a phone, $look', (t) async {
      final w = await open(t, _tools, size: const Size(330, 320), window: const Size(370, 420), touch: true);
      await t.tapAt(w.place('r1', 'power'));
      await t.pump(const Duration(milliseconds: 400));
      await t.pump();
      await matches('phone_$look');
    }, skip: skip);

    /// The settled box with [tool] run on the active cell r1.[field].
    Future<CollectionWorld> ran(
      WidgetTester t,
      CollectionTool tool, {
      String field = 'power',
      Size size = const Size(520, 420),
      Size window = const Size(560, 460),
      bool touch = false,
    }) async {
      final w = await open(t, _filtered, size: size, window: window, touch: touch);
      await w.clickAt(w.heading('name'));
      w.editor.select(TableSelection(0, w.editor.columnOf(field)));
      await w.settle();
      await w.run(tool);
      await t.pumpAndSettle();
      return w;
    }

    testWidgets('an open record, $look', (t) async {
      final w = await open(t, _tools, size: const Size(560, 400), window: const Size(600, 460));
      await w.click('r2', 'name');
      await w.run(CollectionTool.openRecord);
      await matches('record_$look');
      await w.key(LogicalKeyboardKey.tab);
      await w.key(LogicalKeyboardKey.tab);
      await w.enter();
      await matches('record_choice_$look');
    }, skip: skip);

    testWidgets('a form on a phone, $look', (t) async {
      final form = changed(on(_tools).addView('Form', CollectionViewKind.form));
      final w = CollectionWorld(t, form.data, size: const Size(330, 380));
      w.module.showsView(w.id, form.item!);
      await w.pump(window: const Size(370, 480), brightness: brightness, field: false, touch: true);
      await matches('form_phone_$look');
    }, skip: skip);

    testWidgets('the filter, $look', (t) async {
      await ran(t, CollectionTool.filter);
      await matches('filter_$look');
    }, skip: skip);

    testWidgets('the sort, $look', (t) async {
      await ran(t, CollectionTool.sort);
      await matches('sort_$look');
    }, skip: skip);

    testWidgets('the fields, $look', (t) async {
      await ran(t, CollectionTool.fields);
      await matches('fields_$look');
    }, skip: skip);

    testWidgets('a field\'s settings on a phone, and a type change, $look', (t) async {
      await ran(
        t,
        CollectionTool.fieldSettings,
        field: 'kind',
        size: const Size(330, 500),
        window: const Size(360, 560),
        touch: true,
      );
      await matches('settings_$look');
      await t.tap(find.byKey(const ValueKey('collection-field-type')));
      await t.pumpAndSettle();
      await t.tap(find.text('Number').last);
      await t.pumpAndSettle();
      await matches('type_change_$look');
    }, skip: skip);
  }
}
