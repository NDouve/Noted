// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Where the caret goes in a note opened from the keyboard: the end of its last
// text, whatever block the note ends in. Opening changes nothing.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> _block(String type, String text, {List<Object?> children = const [], Map<String, Object?>? data}) => {
  'type': type,
  'data': {
    'delta': [
      if (text.isNotEmpty) {'insert': text},
    ],
    ...?data,
  },
  if (children.isNotEmpty) 'children': children,
};

void main() {
  const codec = NoteCodec();

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // Opens a note of [blocks] with Enter on its strip, types a Backspace, and
  // gives the caret before it and the note's text after it.
  Future<(Selection?, String)> open(WidgetTester t, List<Object?> blocks) async {
    final box = commitBox(
      createBox(codec, const Bounds(60, 60, 300, 200)).withId('n'),
      codec,
      NoteData({
        'document': {'type': 'page', 'children': blocks},
      }),
    );
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true),
    );
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(key: key, controller: c)),
      ),
    );
    await frames(t);
    final data = (c.page.node('n')! as BoxRecord).data;
    key.currentState!.focusCanvas();
    for (var i = 0; i < 20 && FocusManager.instance.primaryFocus?.debugLabel != 'BoxHost chrome'; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await frames(t);
    expect(c.editingId, 'n');
    expect((c.page.node('n')! as BoxRecord).data, same(data), reason: 'opening changes nothing');
    expect(c.canUndo, isFalse);
    final caret = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState.selection;
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await frames(t);
    final text = (c.page.node('n')! as BoxRecord).snapshotText;
    await t.pumpWidget(const SizedBox());
    c.dispose();
    await t.pump(const Duration(seconds: 1));
    return (caret, text);
  }

  testWidgets('a nested list: the end of its last item', (t) async {
    final (caret, text) = await open(t, [
      _block('bulleted_list', 'parent', children: [
        _block('bulleted_list', 'first'),
        _block('bulleted_list', 'child', children: [_block('bulleted_list', 'deep')]),
      ]),
    ]);
    expect(caret, Selection.collapsed(Position(path: [0, 1, 0], offset: 4)));
    expect(text, allOf(contains('parent'), contains('child'), contains('dee'), isNot(contains('deep'))));
  });

  for (final (name, end) in [
    ('a divider', {'type': 'divider'}),
    ('a picture', {'type': 'image', 'data': {'url': '', 'width': 100.0, 'height': 50.0}}),
  ]) {
    testWidgets('$name at the end: the end of the text before it', (t) async {
      final (caret, text) = await open(t, [_block('paragraph', 'alpha'), _block('paragraph', 'beta'), end]);
      expect(caret, Selection.collapsed(Position(path: [1], offset: 4)));
      expect(text, allOf(contains('alpha'), contains('bet'), isNot(contains('beta'))));
    });
  }

  testWidgets('an empty line at the end has the caret', (t) async {
    final (caret, _) = await open(t, [_block('paragraph', 'alpha'), _block('paragraph', '')]);
    expect(caret, Selection.collapsed(Position(path: [1], offset: 0)));
  });
}
