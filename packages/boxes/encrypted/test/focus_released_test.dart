// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: nothing outside an unlocked box keeps its editor once the box
// locks, is deleted or the page changes, also while the keyboard is nowhere on
// the page: the window is hidden or behind another one, or a dialog or a menu
// is open. The canvas remembers where the keyboard was then, and must not keep
// the note with it.
import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'support.dart';

const pass = 'first passphrase';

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

  Widget app(CanvasController c) => MaterialApp(
    theme: notedThemeData(Brightness.light),
    localizationsDelegates: noteLocalizationsDelegates,
    home: Scaffold(body: PageCanvas(key: key, controller: c)),
  );

  /// An unlocked box with the caret in its note.
  Future<CanvasController> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final inner = bodyPlaintext('noted.note', 1, jsonEncode({
      'document': {'type': 'page', 'children': [
        {'type': 'paragraph', 'data': {'delta': [{'insert': 'SECRETWORD in a line'}]}},
      ]},
    }));
    final (data, _) = await sealedData(passphrase: pass, inner: inner);
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
    await t.pumpWidget(app(c));
    await t.pumpAndSettle();
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETWORD', findRichText: true).last) + const Offset(20, 8));
    await t.pumpAndSettle();
    return c;
  }

  Future<void> leaveWindow(WidgetTester t, List<AppLifecycleState> states) async {
    // Only a desktop's focus manager follows the window.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    FocusManager.instance.listenToApplicationLifecycleChangesIfSupported();
    states.forEach(t.binding.handleAppLifecycleStateChanged);
    expect(FocusManager.instance.primaryFocus, FocusManager.instance.rootScope);
  }

  final aways = <String, Future<void> Function(WidgetTester t)>{
    'the window is hidden': (t) => leaveWindow(t, [AppLifecycleState.inactive, AppLifecycleState.hidden]),
    'the window is inactive': (t) => leaveWindow(t, [AppLifecycleState.inactive]),
    'a dialog is open': (t) async {
      unawaited(showDialog<void>(
        context: key.currentContext!,
        builder: (_) => const AlertDialog(content: TextField(key: ValueKey('dialog-field'), autofocus: true)),
      ));
      await t.pumpAndSettle();
      expect(k('dialog-field'), findsOneWidget);
    },
    'the context menu is open': (t) async {
      await t.tapAt(const Offset(1300, 850), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.text('Select and type'), findsOneWidget);
    },
    "the box's context menu is open": (t) async {
      // On the box's header: the editor takes a right-click on its text itself.
      await t.tap(find.text('Encrypted'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.text('Delete box'), findsOneWidget);
    },
  };

  /// That the page is still in the state of [away] when the note is looked for.
  void expectStill(String away, String end) {
    final window = switch (away) {
      'the window is hidden' => AppLifecycleState.hidden,
      'the window is inactive' => AppLifecycleState.inactive,
      _ => null,
    };
    if (window != null) {
      expect(SchedulerBinding.instance.lifecycleState, window);
      expect(FocusManager.instance.primaryFocus, FocusManager.instance.rootScope);
    }
    expect(k('dialog-field'), away == 'a dialog is open' ? findsOneWidget : findsNothing);
    expect(find.text('Select and type'), away == 'the context menu is open' ? findsOneWidget : findsNothing);
    // A box's menu closes when its box goes.
    final boxMenu = away == "the box's context menu is open" && end != 'the box is deleted';
    expect(find.text('Delete box'), boxMenu ? findsOneWidget : findsNothing);
  }

  final ends = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'the box locks': (t, c) async => access.lockAllNow(),
    'the box is deleted': (t, c) async => c.delete('e'),
    'the page changes': (t, c) async =>
        t.pumpWidget(app(CanvasController(pageOf([], id: 'q'), modules, onChanged: (_) {}))),
  };

  aways.forEach((away, leave) {
    ends.forEach((name, end) {
      // A menu closes with its page, and lets go of the note then.
      if (away.endsWith('context menu is open') && name == 'the page changes') return;
      testWidgets('nothing keeps the note when $name while $away', (t) async {
        final c = await open(t);
        final editor = WeakReference<EditorState>(t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState);
        final document = WeakReference<Document>(editor.target!.document);
        final node = WeakReference<FocusNode>(FocusManager.instance.primaryFocus!);
        expect(node.target!.debugLabel, 'note');
        try {
          await leave(t);
          await end(t, c);
          for (var i = 0; i < 10; i++) {
            await t.pump(const Duration(milliseconds: 5));
          }
          await t.pump(const Duration(seconds: 2));
          expect(find.byType(AppFlowyEditor), findsNothing);
          expectStill(away, name);
          bool kept() => editor.target != null || document.target != null || node.target != null;
          await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
          // An object nothing holds sometimes needs a fourth collection. No frame
          // and no time passes here, so what holds it still does.
          for (var i = 0; i < 10 && kept(); i++) {
            await t.runAsync(() => forceGC(fullGcCycles: 1).timeout(const Duration(seconds: 60)));
          }
          expect(
            (editor: editor.target != null, document: document.target != null, focusNode: node.target != null),
            (editor: false, document: false, focusNode: false),
            reason: 'kept after the box ended',
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        // With semantics on, the page behind a dialog keeps its last semantics,
        // and the note's focus node with it, until the dialog closes.
      }, semanticsEnabled: false);
    });
  });
}
