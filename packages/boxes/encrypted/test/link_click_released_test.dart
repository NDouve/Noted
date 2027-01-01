// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: a click on a link in the light view waits for a second one
// before it opens the dialog (0267). That wait keeps nothing of the box when the
// box ends during it: not the editor the click made, and in a box that can't be
// edited not the note's document. The collection runs while the wait's time has
// not passed, so a wait that was not dropped still holds them.
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/note_light_view.dart' show NoteLightView;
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

  /// An unlocked box whose note is still in the light view.
  Future<CanvasController> open(WidgetTester t, {required bool readOnly}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final inner = bodyPlaintext('noted.note', 1, jsonEncode({
      'document': {'type': 'page', 'children': [
        {'type': 'paragraph', 'data': {'delta': [
          {'insert': 'SECRETLINK', 'attributes': {'href': 'https://secret.example/token'}},
          {'insert': ' tail of the line'},
        ]}},
      ]},
    }));
    final (data, _) = await sealedData(passphrase: pass, inner: inner);
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {}, readOnly: readOnly);
    await t.pumpWidget(app(c));
    await t.pumpAndSettle();
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
    // Unlocking puts the caret in an editable note: it goes elsewhere first.
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    expect(find.byType(NoteLightView), findsOneWidget);
    expect(find.byType(AppFlowyEditor), findsNothing);
    return c;
  }

  final ends = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'the box is deleted': (t, c) async => c.readOnly
        // Deleted elsewhere: a page that can't be edited takes it in.
        ? c.applyExternal(pageOf([], id: c.page.meta.id), save: false)
        : c.delete('e'),
    'the page changes': (t, c) async => t.pumpWidget(app(CanvasController(pageOf([], id: 'q'), modules, onChanged: (_) {}))),
    'the box locks': (t, c) async => access.lockAllNow(),
  };

  for (final readOnly in [false, true]) {
    ends.forEach((name, end) {
      final where = readOnly ? 'a read-only note' : 'the light view';
      testWidgets('a click on a link in $where keeps nothing when $name during its wait', (t) async {
        final c = await open(t, readOnly: readOnly);
        final document = WeakReference<Object>(t.widget<NoteLightView>(find.byType(NoteLightView)).document);
        await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
        await t.pump(const Duration(milliseconds: 20));
        // An editable note is entered at once; the other stays as it is.
        expect(find.byType(AppFlowyEditor), readOnly ? findsNothing : findsOneWidget);
        final kept = readOnly
            ? document
            : WeakReference<Object>(t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState);
        await end(t, c);
        // Frames, far short of the wait (200 ms): the test binding's own frame
        // records go with them.
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 5));
        }
        expect(find.byType(NoteLightView), findsNothing);
        expect(find.byType(AppFlowyEditor), findsNothing);
        await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
        expect(kept.target, isNull, reason: 'the wait for a second click still holds the note');
        await t.pump(const Duration(seconds: 1));
        expect(k('link-address'), findsNothing);
        expect(t.takeException(), isNull);
      });
    });
  }
}
