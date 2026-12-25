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

// The note shown.
BoxRecord _note() => _box('n', const Bounds(80, 60, 320, 40), [
  'Shopping for the week',
  'Milk, bread and a dozen eggs from the market on Saturday morning, before the queue gets long.',
  'Ask about the late delivery.',
]);

// Another writer's version of the note, so the conflict tag shows.
BoxRecord _conflicted(BoxRecord note) => note.withConflict(
  BoxConflict.other(node: _box('n', const Bounds(80, 60, 320, 40), ['Buy milk']).toRaw(), at: 1),
);

void main() {
  setUpAll(_loadFonts);

  Future<void> golden(
    WidgetTester t,
    String name,
    BoxRecord note, {
    required Brightness brightness,
    required Size size,
    bool readOnly = false,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(note)
          .insertNode(_box('m', const Bounds(80, 300, 300, 40), ['Hidden note'])),
      ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true),
    );
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: notedThemeData(brightness),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(controller: c, readOnly: readOnly, boxTypeName: (_) => 'Note'),
        ),
      ),
    );
    await t.pump();
    expect(c.enterFocusView('n'), isTrue);
    await t.pumpAndSettle();
    // The page's issues open by themselves; put away, the tag and the issues
    // icon stay.
    if (note.isConflicted) {
      await t.tap(find.text('Silence'));
      await t.pumpAndSettle();
    }
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/focus_view_note_$name.png'));
  }

  const wide = Size(1000, 520);
  const phone = Size(390, 520);
  final skip = !Platform.isLinux;

  for (final b in Brightness.values) {
    for (final (name, size) in [('wide', wide), ('phone', phone)]) {
      testWidgets(
        'a note, ${b.name}, $name',
        (t) => golden(t, '${b.name}_$name', _conflicted(_note()), brightness: b, size: size),
        skip: skip,
      );
    }
  }

  testWidgets(
    'a note on a read-only page',
    (t) => golden(t, 'read_only', _note(), brightness: Brightness.light, size: wide, readOnly: true),
    skip: skip,
  );

  testWidgets(
    'a note with a label tag and a conflict, phone',
    (t) => golden(
      t,
      'label_conflict_phone',
      _conflicted(_note().withLabel(BoxLabel.snapshot)),
      brightness: Brightness.light,
      size: phone,
    ),
    skip: skip,
  );
}
