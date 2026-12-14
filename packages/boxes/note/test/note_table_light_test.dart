// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A note with a table (no stored sizes) and a height set by the user: the
// editor that waited for the table's measurements is thrown away, and the
// light view that takes its place is made from the saved data, never from
// the document of the editor that was disposed. Clicking, typing, ticking a
// to-do and Ctrl+clicking a link all still work on it.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/note_light_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> para(String s, {String? href}) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {
        'insert': s,
        if (href != null) 'attributes': {'href': href},
      },
    ],
  },
};

BoxRecord note() {
  const codec = NoteCodec();
  final data = NoteData({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'table',
          'data': {
            'colsLen': 1,
            'rowsLen': 1,
            'colDefaultWidth': 80.0,
            'rowDefaultHeight': 40.0,
            'colMinimumWidth': 40.0,
            'borderWidth': 2.0,
          },
          'children': [
            {
              'type': 'table/cell',
              'data': {'colPosition': 0, 'rowPosition': 0},
              'children': [para('cell')],
            },
          ],
        },
        para('first line'),
        para('second line here'),
        {
          'type': 'todo_list',
          'data': {
            'checked': false,
            'delta': [
              {'insert': 'a task'},
            ],
          },
        },
        para('the linked words', href: 'https://x.example/a'),
      ],
    },
  });
  return BoxRecord.create(
    id: 'n',
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: const Bounds(100, 100, 400, 300),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  ).withFixedHeight(true);
}

void main() {
  late CanvasController c;

  Future<void> frames(WidgetTester t, [int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final m = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true);
    c = CanvasController(
      NotedPage.create(
        PageMeta.create(id: 'p', title: '', order: 0),
      ).insertNode(note()),
      m,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await frames(t);
  }

  String saved() => (c.page.nodes.single as BoxRecord).data!.decode().toString();

  testWidgets('the light view is made from the saved data, not from the '
      'disposed editor', (t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final m = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true);
    c = CanvasController(
      NotedPage.create(
        PageMeta.create(id: 'p', title: '', order: 0),
      ).insertNode(note()),
      m,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    final seen = <Document>[];
    final editorDocs = <Document>[];
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 16));
      if (find.byType(AppFlowyEditor).evaluate().isNotEmpty) {
        editorDocs.add(
          t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState.document,
        );
        continue;
      }
      final light = find.byType(NoteLightView);
      if (light.evaluate().isEmpty) continue;
      final d = t.widget<NoteLightView>(light).document;
      if (seen.isEmpty || !identical(seen.last, d)) seen.add(d);
    }
    // Once the editor is gone, the light view shows a
    // document made from the saved data, not the editor's.
    expect(editorDocs, isNotEmpty);
    expect(editorDocs.any((d) => identical(d, seen.last)), isFalse);
    expect(seen.last.root.children, hasLength(5));
  });

  testWidgets('typing after a click in the light view reaches the page', (
    t,
  ) async {
    await pump(t);
    final r = t.getRect(find.textContaining('second line', findRichText: true));
    await t.tapAt(r.centerLeft + const Offset(60, 0));
    await frames(t);
    expect(t.testTextInput.hasAnyClients, isTrue);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'secoTYPEDnd line here',
        selection: TextSelection.collapsed(offset: 9),
      ),
    );
    await frames(t);
    expect(saved(), contains('TYPED'));
    expect(t.takeException(), isNull);
  });

  testWidgets('a click puts the caret where it was made', (t) async {
    await pump(t);
    final r = t.getRect(find.textContaining('second line', findRichText: true));
    await t.tapAt(r.centerLeft + const Offset(60, 0));
    await frames(t);
    final e = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    expect(e.selection?.start.path, [2]);
  });

  testWidgets('a to-do can be ticked in the light view', (t) async {
    await pump(t);
    final r = t.getRect(find.textContaining('a task', findRichText: true));
    await t.tapAt(Offset(r.left - 14, r.center.dy));
    await frames(t);
    expect(saved(), contains('checked: true'));
  });

  testWidgets('Ctrl+click opens a link in the light view', (t) async {
    final opened = <String>[];
    final before = linkOpener;
    linkOpener = (u) async => opened.add(u);
    addTearDown(() => linkOpener = before);
    await pump(t);
    final r = t.getRect(find.textContaining('the linked', findRichText: true));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(r.centerLeft + const Offset(30, 0));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
    expect(opened, ['https://x.example/a']);
  });
}
