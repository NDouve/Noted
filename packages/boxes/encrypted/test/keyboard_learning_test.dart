// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (decisions 0247, 0250): the unlocked encrypted box's editor
// opens its text input with keyboard learning, suggestions and autocorrect
// off, as the link and equation dialogs do.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _p1 = 'first passphrase';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'the unlocked editor turns keyboard learning, suggestions and autocorrect off ($platform)',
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
    debugSealCounters.reset();
    debugAllowWeakKdf = true;
    final access = FakeEncryptedAccess();
    final module = EncryptedModule(access: access, derive: fakeDerive);
    final modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final (data, _) = await sealedData(
      passphrase: _p1,
      inner: noteInner('hello'),
    );
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('enc-unlock')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('enc-passphrase')), _p1);
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    await t.pumpAndSettle();
    t.testTextInput.log.clear();
    await t.tap(find.byType(NoteEditorView));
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
    expect(config['enableIMEPersonalizedLearning'], isFalse);
    expect(config['enableSuggestions'], isFalse);
    expect(config['autocorrect'], isFalse);
  }
}
