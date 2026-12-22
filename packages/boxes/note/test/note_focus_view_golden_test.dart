// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view as it looks: a note at a wide window and at phone width.
//
// The goldens are made on Linux with `flutter test --update-goldens`; the
// package's flutter_test_config.dart lets 0.5 % of the pixels differ.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Future<void> _loadFonts() async {
  final loader = FontLoader('Inter');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
    loader.addFont(
      Future.value(
        ByteData.sublistView(
          File('../../../app/assets/fonts/Inter/Inter-$w.ttf')
              .readAsBytesSync(),
        ),
      ),
    );
  }
  await loader.load();
}

BoxRecord _box(String id, Bounds at, List<String> lines) => commitBox(
  createBox(const NoteCodec(), at).withId(id),
  const NoteCodec(),
  NoteData({
    'document': {
      'type': 'page',
      'children': [
        for (final l in lines)
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': l},
              ],
            },
          },
      ],
    },
  }),
);

void main() {
  setUpAll(_loadFonts);

  for (final b in Brightness.values) {
    for (final (name, size) in [
      ('wide', const Size(1000, 520)),
      ('phone', const Size(390, 520)),
    ]) {
      testWidgets('a note, ${b.name}, $name', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        // Another writer's version of the note, so the conflict tag shows.
        final other = _box('n', const Bounds(80, 60, 320, 40), ['Buy milk']);
        final note = _box('n', const Bounds(80, 60, 320, 40), [
          'Shopping for the week',
          'Milk, bread and a dozen eggs from the market on Saturday morning, before the queue gets long.',
          'Ask about the late delivery.',
        ]).withConflict(BoxConflict.other(node: other.toRaw(), at: 1));
        final c = CanvasController(
          NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
              .insertNode(note)
              .insertNode(
                _box('m', const Bounds(80, 300, 300, 40), ['Hidden note']),
              ),
          ModuleRegistry()
            ..register(const NoteModule(), alwaysOn: true, isDefault: true),
        );
        await t.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: notedThemeData(b),
            localizationsDelegates: noteLocalizationsDelegates,
            home: Scaffold(
              body: PageCanvas(controller: c, boxTypeName: (_) => 'Note'),
            ),
          ),
        );
        await t.pump();
        c.enterFocusView('n');
        await t.pumpAndSettle();
        // The page's issues open by themselves; put away, the tag and the
        // issues icon stay.
        await t.tap(find.text('Silence'));
        await t.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/focus_view_note_${b.name}_$name.png'),
        );
      }, skip: !Platform.isLinux);
    }
  }
}
