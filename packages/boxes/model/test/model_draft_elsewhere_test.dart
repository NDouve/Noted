// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A title or a link another device gave while one was typed isn't written over.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_core/noted_core.dart' show commitBox, notedPageLink;

import 'model_ui_support.dart';

const _both = 'The model changed elsewhere too. Both versions are kept.';

void main() {
  Future<ModelWorld> open(WidgetTester t) async {
    final folder = ModelFolder();
    final w = ModelWorld(t, folder: folder, data: modelData(folder, rackStl(), more: {'link': 'https://example.org/old'}));
    await w.pump(window: const Size(1100, 1500));
    await w.enter();
    return w;
  }

  /// Gives the page what [change] makes of the box, as sync does.
  Future<void> outside(ModelWorld w, ModelOutcome Function(ModelCommands commands) change) async {
    final data = (change(ModelCommands(w.saved)) as ModelChanged).data;
    w.c.applyExternal(
      w.c.page.replaceNode(commitBox(w.record, w.module.codec, data, device: 'other', at: 1900000000000)),
      save: false,
    );
    await w.settle();
  }

  Future<void> typeLink(ModelWorld w) async {
    await w.tap(find.text('Change'));
    await w.t.enterText(find.widgetWithText(TextField, 'Web address'), 'https://example.org/mine');
    await w.settle();
  }

  for (final (what, type, theirs) in <(String, Future<void> Function(ModelWorld), ModelOutcome Function(ModelCommands))>[
    (
      'title',
      (w) async {
        await w.t.enterText(find.widgetWithText(TextField, 'Title'), 'Mine');
        await w.settle();
      },
      (c) => c.setTitle('Theirs'),
    ),
    ('link', typeLink, (c) => c.setLink('https://example.org/theirs')),
  ]) {
    testWidgets('a $what another device changed while one was typed: both are kept', (t) async {
      final w = await open(t);
      await type(w);
      await outside(w, theirs);
      w.c.commitOpenEditors();
      await w.settle();
      expect(w.record.hasRecordedConflicts, isTrue);
      expect(w.control.notice, _both);
    });
  }

  testWidgets('a title typed beside an unrelated change is written as it is', (t) async {
    final w = await open(t);
    await t.enterText(find.widgetWithText(TextField, 'Title'), 'Mine');
    await w.settle();
    await outside(w, (c) => c.setLink('https://example.org/theirs'));
    w.c.commitOpenEditors();
    await w.settle();
    expect((w.saved.title, w.saved.linkText), ('Mine', 'https://example.org/theirs'));
    expect(w.record.hasRecordedConflicts, isFalse);
  });

  testWidgets('a title typed on after a space at its end was left out is one plain edit', (t) async {
    final w = await open(t);
    final field = find.widgetWithText(TextField, 'Title');
    for (final typed in ['My', 'My ', 'My rack']) {
      await t.enterText(field, typed);
      w.c.commitOpenEditors();
      await w.settle();
    }
    expect(w.saved.title, 'My rack');
    expect(w.record.hasRecordedConflicts, isFalse);
    expect(w.control.notice, isNot(_both));
    w.c.undo();
    await w.settle();
    expect(w.saved.title, 'My');
  });

  testWidgets('a link typed and dropped before is no longer compared with', (t) async {
    final w = await open(t);
    await typeLink(w);
    await w.tap(find.text('Cancel'));
    await outside(w, (c) => c.setLink(notedPageLink('0123456789abcdef')));
    // A page's address isn't shown, so the field is empty: saving it removes the link.
    await w.tap(find.text('Change'));
    await w.tap(find.text('Save link'));
    expect(w.saved.linkText, '');
    expect(w.record.hasRecordedConflicts, isFalse);
    expect(w.control.notice, isNot(_both));
  });
}
