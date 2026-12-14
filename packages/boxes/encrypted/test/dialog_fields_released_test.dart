// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The text fields of an encrypted box's dialogs (the link address, the
// passphrase) keep nothing once the dialog is gone, by any way it closes
// (invariant 3, decisions 0010 and 0247). Flutter keeps the last text input
// connection and the field state it was made for, so what stays reachable is
// checked directly: the retained field state's value and controller, the text
// its render object last painted, and the configuration sent to the platform
// (no autofill entry, which would carry the text).

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';
const _href = 'https://secret.example/token';

void main() {
  late FakeEncryptedAccess access;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<CanvasController> pumpBox(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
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
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {
                      'insert': 'SECRETLINK',
                      'attributes': {'href': _href},
                    },
                    {'insert': ' tail of the line'},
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
        home: Scaffold(body: PageCanvas(key: key, controller: c)),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  Future<void> unlock(WidgetTester t) async {
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
  }

  Future<void> openLinkDialog(WidgetTester t) async {
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true)) + const Offset(150, 8));
    await frames(t);
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.pump(const Duration(milliseconds: 220));
    await frames(t);
    expect(k('link-address'), findsOneWidget, reason: 'the link dialog opened');
  }

  // What stays reachable from a field once it is gone.
  ({EditableTextState state, RenderEditable paint, TextEditingController controller}) hold(WidgetTester t, Finder field) {
    final editable = find.descendant(of: field, matching: find.byType(EditableText));
    final state = t.state<EditableTextState>(editable);
    return (state: state, paint: state.renderEditable, controller: state.widget.controller);
  }

  void expectEmpty(({EditableTextState state, RenderEditable paint, TextEditingController controller}) h, String what) {
    expect(h.state.textEditingValue.text, isEmpty, reason: '$what: the retained field state');
    expect(h.controller.text, isEmpty, reason: '$what: its controller');
    expect(h.paint.text?.toPlainText() ?? '', isEmpty, reason: '$what: the text it last painted');
  }

  // The configuration the field sent the platform has no autofill entry,
  // which would carry the text (and let the system offer to save it).
  void expectNoAutofill(WidgetTester t, String what) {
    final args = t.testTextInput.setClientArgs;
    expect(args, isNotNull, reason: '$what: the field is the current client');
    expect(args!['autofill'], isNull, reason: '$what: no autofill entry in ${jsonEncode(args)}');
  }

  final linkWays = <String, Future<void> Function(WidgetTester t)>{
    'Escape': (t) async => t.sendKeyEvent(LogicalKeyboardKey.escape),
    'Cancel': (t) async => t.tap(find.text('Cancel')),
    'Save': (t) async => t.tap(k('link-save')),
    'a tap outside': (t) async => t.tapAt(const Offset(5, 5)),
    'the lock': (t) async => access.lockAllNow(),
  };
  linkWays.forEach((how, close) {
    testWidgets('the link dialog\'s field holds nothing after $how', (t) async {
      await pumpBox(t);
      await unlock(t);
      await openLinkDialog(t);
      expectNoAutofill(t, 'link address');
      final h = hold(t, find.byType(AlertDialog));
      expect(h.controller.text, _href);
      await close(t);
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));
      expectEmpty(h, 'while closing');
      await t.pump();
      await frames(t, 12);
      expect(k('link-address'), findsNothing);
      expectEmpty(h, 'link address after $how');
    });
  });

  final passphraseWays = <String, Future<void> Function(WidgetTester t)>{
    'Escape': (t) async => t.sendKeyEvent(LogicalKeyboardKey.escape),
    'Cancel': (t) async => t.tap(k('enc-cancel')),
    'OK': (t) async => t.tap(k('enc-ok')),
    'a tap outside': (t) async => t.tapAt(const Offset(5, 5)),
  };
  passphraseWays.forEach((how, close) {
    testWidgets('the passphrase dialog\'s field holds nothing after $how', (t) async {
      await pumpBox(t);
      await t.tap(k('enc-unlock'));
      await t.pumpAndSettle();
      await t.enterText(k('enc-passphrase'), _pass);
      expectNoAutofill(t, 'passphrase');
      final h = hold(t, k('enc-passphrase'));
      expect(h.controller.text, _pass);
      await close(t);
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));
      expectEmpty(h, 'while closing');
      await t.pump();
      await frames(t, 12);
      expect(k('enc-passphrase'), findsNothing);
      expectEmpty(h, 'passphrase after $how');
    });
  });
  // appflowy's image menu has an address field that is neither private input
  // nor behind the secure copy, so the slash menu of an encrypted box leaves
  // the Image item out.
  testWidgets('the slash menu of an unlocked box has no Image item', (t) async {
    await pumpBox(t);
    await unlock(t);
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true)) + const Offset(150, 8));
    await frames(t);
    final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
    editor.selection = Selection.collapsed(Position(path: [0], offset: 2));
    await frames(t);
    final text = t.testTextInput.editingState!['text'] as String;
    t.testTextInput.updateEditingValue(
      TextEditingValue(text: '$text/', selection: TextSelection.collapsed(offset: text.length + 1)),
    );
    await frames(t);
    expect(find.byType(SelectionMenuWidget), findsOneWidget, reason: 'the menu is open');
    expect(find.descendant(of: find.byType(SelectionMenuWidget), matching: find.text('H3')), findsOneWidget);
    expect(find.descendant(of: find.byType(SelectionMenuWidget), matching: find.text('Bulleted List')), findsOneWidget);
    expect(find.descendant(of: find.byType(SelectionMenuWidget), matching: find.text('Image')), findsNothing);
  });
}
