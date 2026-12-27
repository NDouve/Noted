// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A title typed in Focus view isn't lost however the view is left.

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_ui_support.dart';

Future<ModelWorld> _typed(WidgetTester t, {String words = 'Rack'}) async {
  final folder = ModelFolder();
  final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()), boxes: 2);
  await w.pump();
  // As on a page: the box is selected, then opened.
  await w.select();
  await w.enter();
  await t.enterText(find.widgetWithText(TextField, 'Title'), words);
  await w.settle();
  expect(w.saved.title, isEmpty, reason: 'not written while typing');
  return w;
}

void main() {
  final ways = <(String, Future<void> Function(ModelWorld w))>[
    ('the back button by mouse', (w) async {
      await w.t.tap(find.text('Leave Focus view'), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.c.focusViewId, isNull);
    }),
    ('the back button by touch', (w) async {
      await w.t.tap(find.text('Leave Focus view'), kind: PointerDeviceKind.touch);
      await w.settle();
      expect(w.c.focusViewId, isNull);
    }),
    ('the Panel command', (w) async {
      await w.tap(find.descendant(of: find.byType(ModelDrawing), matching: find.byTooltip('Panel')));
      expect(find.widgetWithText(TextField, 'Title'), findsNothing);
      expect(w.c.focusViewId, isNotNull);
    }),
    // In Focus view nothing else deselects it.
    ('selecting another box', (w) => w.select(w.ids[1])),
    ('leaving Focus view', (w) => w.leave()),
    ('a save, a page switch or a close', (w) async {
      w.c.commitOpenEditors();
      await w.settle();
    }),
  ];

  for (final (how, leave) in ways) {
    testWidgets('a typed title is written by $how', (t) async {
      final w = await _typed(t);
      await leave(w);
      expect(w.saved.title, 'Rack');
    });
  }

  testWidgets('Escape drops a typed title, and the view stays', (t) async {
    final w = await _typed(t);
    await w.key(LogicalKeyboardKey.escape);
    expect(w.c.focusViewId, isNotNull);
    expect(t.widget<TextField>(find.widgetWithText(TextField, 'Title')).controller!.text, isEmpty);
    await w.leave();
    expect(w.saved.title, isEmpty);
  });

  testWidgets('a drag decodes the box no more than once', (t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl()));
    await w.pump();
    await w.enter();
    final seen = Set<ModelData>.identity()..add(w.control.data);
    final viewport = w.control.viewport;
    void look() => seen.add(w.control.data);
    viewport.addListener(look);
    for (var i = 0; i < 10; i++) {
      await w.drag(const Offset(8, 3));
      look();
    }
    viewport.removeListener(look);
    expect(seen, hasLength(1));
    w.control.setTitle('New');
    await w.settle();
    expect(w.control.data.title, 'New', reason: 'read anew when it changes');
  });
}
