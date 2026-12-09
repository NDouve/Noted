// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A plain note box keeps the keyboard's default input configuration; only a
// box with `privateInput` (the encrypted box's) turns learning off.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord _note() {
  const codec = NoteCodec();
  final data = NoteData({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': 'hello world'},
            ],
          },
        },
      ],
    },
  });
  return BoxRecord.create(
    id: 'n',
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: const Bounds(100, 100, 300, 40),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  );
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'a plain note box keeps the default input configuration ($platform)',
      (t) async {
        // Reset in the body: the binding checks the override before teardowns run.
        debugDefaultTargetPlatformOverride = platform;
        try {
          await _check(t);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}

Future<void> _check(WidgetTester t) async {
  {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true);
    final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
        .insertNode(_note());
    final c = CanvasController(page, modules);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    t.testTextInput.log.clear();
    await t.tap(find.textContaining('hello world', findRichText: true));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    final editor = t
        .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
        .editorState;
    editor.selection = Selection.collapsed(Position(path: [0], offset: 2));
    await t.pump();

    final set = t.testTextInput.log
        .where((m) => m.method == 'TextInput.setClient')
        .toList();
    expect(set, isNotEmpty);
    final config = (set.last.arguments as List)[1] as Map;
    expect(config['enableIMEPersonalizedLearning'], isTrue);
    expect(config['enableSuggestions'], isTrue);
    expect(config['autocorrect'], isTrue);
  }
}
