// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A click on a link in an unlocked encrypted box (invariant 3, decisions 0010,
// 0247 and 0250): the menu that opens is Noted's dialog, closed and cleared by
// every way the box can lock or go away, and Copy link is the secure copy.
// appflowy's own link menu sits in the root overlay and showed the decrypted
// address after the lock.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/toolbar/desktop/items/link/link_menu.dart' show LinkMenu;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
// ignore: implementation_imports
import 'package:noted_box_note/src/math_blocks.dart' show showMathDialog;
// ignore: implementation_imports
import 'package:noted_box_note/src/note_editor_state.dart';
// ignore: implementation_imports
import 'package:noted_box_note/src/note_link.dart' show openLink, registerLinkLockSignal, showLinkDialog;
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const _pass = 'first passphrase';
const _href = 'https://secret.example/token';

void main() {
  late FakeEncryptedAccess access;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  late List<MethodCall> platform;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
    platform = [];
    AppFlowyClipboard.lastText = null;
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Widget app(CanvasController c) => MaterialApp(
    theme: notedThemeData(Brightness.light),
    localizationsDelegates: noteLocalizationsDelegates,
    home: Scaffold(body: PageCanvas(key: key, controller: c)),
  );

  Future<CanvasController> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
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
    await t.pumpWidget(app(c));
    await t.pumpAndSettle();
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
    // The first click makes the editor, the second one lands on the link.
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true)) + const Offset(150, 8));
    await frames(t);
    expect(find.byType(AppFlowyEditor), findsOneWidget);
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.pump(const Duration(milliseconds: 220));
    await frames(t);
    expect(k('link-address'), findsOneWidget, reason: 'the link dialog opened');
    return c;
  }

  List<String> fields(WidgetTester t) => [
    for (final e in t.widgetList<EditableText>(find.byType(EditableText))) e.controller.text,
  ];

  final ways = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'lock all': (t, c) async => access.lockAllNow(),
    'the box\'s own Lock': (t, c) async => t.widget<IconButton>(k('enc-lock')).onPressed!(),
    'the box deleted': (t, c) async => c.delete('e'),
    'a page switch': (t, c) async => t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(
            key: key,
            controller: CanvasController(pageOf([], id: 'q'), modules, onChanged: (_) {}),
          ),
        ),
      ),
    ),
  };

  ways.forEach((how, lock) {
    testWidgets('the link menu of a clicked link is gone, with its address, after $how', (t) async {
      final c = await open(t);
      expect(find.byType(LinkMenu), findsNothing, reason: 'appflowy\'s own menu never opens');
      expect(fields(t), [_href]);
      await lock(t, c);
      await frames(t, 12);
      await t.pumpAndSettle();
      expect(fields(t), isEmpty);
      expect(k('link-address'), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('the dialog\'s address field keeps keyboard learning off', (t) async {
    await open(t);
    final f = t.widget<EditableText>(find.byType(EditableText));
    expect(f.enableIMEPersonalizedLearning, isFalse);
    expect(f.enableSuggestions, isFalse);
    expect(f.autocorrect, isFalse);
  });

  testWidgets('Copy link is the secure copy: nothing on the clipboard, nothing kept by the editor', (t) async {
    await open(t);
    await t.tap(k('link-copy'));
    await frames(t);
    expect(access.copies, [_href]);
    access.lockAllNow();
    await t.pumpAndSettle();
    expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
    expect(AppFlowyClipboard.lastText, isNull);
  });

  for (final button in ['link-copy', 'link-open']) {
    testWidgets('$button pressed between the lock and the next frame does nothing', (t) async {
      final opened = <String>[];
      final before = linkOpener;
      linkOpener = (u) async => opened.add(u);
      addTearDown(() => linkOpener = before);
      await open(t);
      access.copies.clear();
      final press = t.widget<ButtonStyleButton>(k(button)).onPressed!;
      access.lockAllNow();
      await Future<void>.value();
      press();
      await frames(t, 12);
      await t.pumpAndSettle();
      expect(access.copies, isEmpty);
      expect(opened, isEmpty);
      expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      expect(k('link-address'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  for (final dialog in ['link', 'equation', 'program']) {
    testWidgets('a lock between the request for the $dialog dialog and its first frame: it never shows the text', (t) async {
      await open(t);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      final lock = ChangeNotifier();
      addTearDown(lock.dispose);
      final editor = NoteEditorState(document: Document.blank(), options: NoteEditorOptions(copyHandler: (_) => true, lockSignal: lock));
      addTearDown(editor.dispose);
      final context = key.currentContext!;
      final Future<Object?> answer = switch (dialog) {
        'link' => showLinkDialog(context, initial: _href, canRemove: true, copyHandler: (_) => true, lockSignal: lock),
        'equation' => showMathDialog(context, initial: 'SECRETX', block: true, editor: editor),
        // A name with a % asks on every system; .exe alone only on Windows.
        _ => () {
          final gone = registerLinkLockSignal(lock);
          addTearDown(gone);
          return openLink(r'C:\SECRETDIR\SECRETNAME%.exe', context: context);
        }(),
      };
      // ignore: invalid_use_of_visible_for_testing_member, invalid_use_of_protected_member
      lock.notifyListeners();
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
        // The question's first frame is fully transparent (its fade starts).
        if (dialog != 'program' || i > 0) expect(find.textContaining('SECRET'), findsNothing);
        expect([for (final f in fields(t)) if (f.isNotEmpty) f], isEmpty);
      }
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await answer;
      expect(t.takeException(), isNull);
    });
  }

  for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
    testWidgets('a lock while the window is ${state.name} takes the open link dialog away', (t) async {
      await open(t);
      t.binding.handleAppLifecycleStateChanged(state);
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      access.lockAllNow();
      // Only frames something asked for, as the engine draws them.
      for (var i = 0; i < 10 && WidgetsBinding.instance.hasScheduledFrame; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(k('link-address'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  testWidgets('a lock inside the wait for a second click: no menu, no error afterwards', (t) async {
    await open(t);
    // Close the first dialog, click again and lock before the 200 ms are up.
    await t.tap(find.text('Cancel'));
    await frames(t);
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.pump(const Duration(milliseconds: 50));
    access.lockAllNow();
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await frames(t, 12);
    await t.pumpAndSettle();
    expect(fields(t), isEmpty);
    expect(k('link-address'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
