// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A note keeps the blocks of its last copy in memory for a paste with the
// formatting. An encrypted box's note must not (invariant 3): its copy and its
// cut go to the secure copy only, and nothing is kept, before or after a lock.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';

void main() {
  for (final key in [LogicalKeyboardKey.keyC, LogicalKeyboardKey.keyX]) {
    testWidgets('Ctrl+${key.keyLabel} in an encrypted note keeps nothing, also after it locks', (t) async {
      debugAllowWeakKdf = true;
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final page = GlobalKey<PageCanvasState>();
      final access = FakeEncryptedAccess(context: () => page.currentContext);
      final modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(EncryptedModule(access: access, derive: fakeDerive));
      final platform = <MethodCall>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        platform.add(call);
        return null;
      });
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final (data, _) = await sealedData(
        passphrase: _pass,
        inner: bodyPlaintext(
          'noted.note',
          1,
          jsonEncode({
            'document': {
              'type': 'page',
              'children': [
                {
                  'type': 'heading',
                  'data': {
                    'level': 1,
                    'delta': [
                      {'insert': 'SECRETHEAD'},
                    ],
                  },
                },
              ],
            },
          }),
        ),
      );
      final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(
            body: PageCanvas(key: page, controller: c),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('enc-unlock')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('enc-passphrase')), _pass);
      await t.tap(find.byKey(const ValueKey('enc-ok')));
      await t.pumpAndSettle();
      Future<void> frames() async {
        for (var i = 0; i < 8; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
      }

      await t.tapAt(t.getTopLeft(find.textContaining('SECRETHEAD', findRichText: true)) + const Offset(60, 8));
      await frames();
      final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      editor.selection = Selection.single(path: [0], startOffset: 0, endOffset: 10);
      // The note's own copy refuses this editor, whoever calls it.
      expect(await NoteClipboard.copySelection(editor), isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames();
      expect(access.copies, ['SECRETHEAD'], reason: 'the secure copy');
      expect(NoteClipboard.debugCopied, isNull);
      access.lockAllNow();
      await t.pumpAndSettle();
      expect(NoteClipboard.debugCopied, isNull);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }
}
