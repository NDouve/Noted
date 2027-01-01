// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Focus view on one box closes every other encrypted box (invariants R-1): a
// hidden box holds no text and no key, and opens again when it is shown only
// if hiding is what closed it.

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/encrypted_module.dart' show encryptedBoxDebugState;
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _pass = 'first passphrase';
const _closed = (plain: false, lastJson: false, dataKey: false);
const _open = (plain: true, lastJson: true, dataKey: true);

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule module;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  late CanvasController c;
  late List<NotedPage> saved;
  Completer<void>? deriveGate;

  // Boxes 'a' and 'b' of one scope and one key setting.
  late EncryptedBoxData a;
  late SecretKeyData aKey;
  late EncryptedBoxData b;

  setUp(() {
    debugSealCounters.reset();
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    deriveGate = null;
    module = EncryptedModule(
      access: access,
      derive: (r) async {
        await deriveGate?.future;
        return fakeDerive(r);
      },
    );
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    saved = [];
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> show(WidgetTester t, CanvasController on, {bool readOnly = false}) async {
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: on,
            builder: (_, _) => PageCanvas(
              key: key,
              controller: on,
              readOnly: readOnly,
              disallowedTypes: on.disallowedTypes,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> putKek() async => module.session.put(a.scope, a.kdf, await fakeKek(_pass, a.kdf));

  // The page of 'a', 'b' and a plain note 'n'. With [held], this run has the
  // scope's key and both boxes open as they mount.
  Future<void> pump(
    WidgetTester t, {
    bool held = true,
    bool readOnly = false,
    bool without = false,
    String? inner,
  }) async {
    t.view.physicalSize = const Size(1400, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    (a, aKey) = await sealedData(passphrase: _pass, inner: inner ?? noteInner('alpha words'));
    (b, _) = await sealedData(passphrase: _pass, kdf: a.kdf, inner: noteInner('beta words'));
    if (held) await putKek();
    const note = NoteCodec();
    c = CanvasController(
      pageOf([
        if (!without) encryptedRecord('a', a),
        encryptedRecord('b', b, y: 400),
        BoxRecord.create(
          id: 'n',
          typeId: note.typeId,
          dataVersion: note.dataVersion,
          bounds: const Bounds(100, 700, 360, 120),
          data: RawJson.encode(noteDoc('plain')),
          snapshotText: 'plain',
          rev: 'r-n',
        ),
      ]),
      modules,
      onChanged: saved.add,
    );
    await show(t, c, readOnly: readOnly);
    saved.clear();
  }

  BoxRecord record(String id) => c.page.node(id)! as BoxRecord;
  String raw(String id) => record(id).data!.text;
  Object? state(String id) => encryptedBoxDebugState(id);
  void replace(EncryptedBoxData data, {String rev = 'r-next'}) =>
      c.applyExternal(c.page.replaceNode(encryptedRecord('a', data, rev: rev)), save: false);
  void nothingCommitted(String id, String text) {
    expect(raw(id), text);
    for (final p in saved) {
      expect((p.node(id)! as BoxRecord).data!.text, text);
    }
  }

  // The text the box holds in the record, opened with its data key.
  String sealedText(String id, SecretKeyData dataKey) {
    final data = storedData(c.page, id);
    return jsonEncode(openBody(dataKey, data.body!, data.kid));
  }

  Finder shown(String text) => find.textContaining(text, findRichText: true);

  EditorState editorOf(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  // Puts the caret at the end of the first line of box [id].
  Future<EditorState> edit(WidgetTester t, String id) async {
    await t.tapAt(t.getTopLeft(shown(id == 'a' ? 'alpha' : 'beta')) + const Offset(20, 8));
    await frames(t);
    final editor = editorOf(t);
    editor.selection = Selection.collapsed(Position(path: [0], offset: editor.getNodeAtPath([0])!.delta!.length));
    await t.pump();
    return editor;
  }

  Future<void> hide(WidgetTester t, [String id = 'b']) async {
    expect(c.enterFocusView(id), isTrue);
    await t.pumpAndSettle();
    expect(state('a'), _closed);
  }

  Future<void> leave(WidgetTester t) async {
    c.leaveFocusView();
    await t.pumpAndSettle();
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t, 2);
  }

  group('the box shown', () {
    testWidgets('keeps its editor, selection and undo; the hidden one is not saved again', (t) async {
      await pump(t);
      final editor = await edit(t, 'b');
      await editor.insertTextAtCurrentSelection(' typed');
      await frames(t, 2);
      final selection = editor.selection;
      final before = (raw: raw('a'), rev: record('a').rev);
      await hide(t);
      expect(editorOf(t), same(editor));
      expect(editor.selection, selection);
      expect(state('b'), _open);
      expect(state('a'), _closed);
      await leave(t);
      expect(editorOf(t), same(editor));
      expect(state('a'), _open);
      expect((raw: raw('a'), rev: record('a').rev), before);
      nothingCommitted('a', before.raw);
      editor.undoManager.undo();
      await frames(t, 2);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), 'beta words');
    });
  });

  group('an unlock under way when the box is hidden opens nothing and keeps no key', () {
    Future<void> press(WidgetTester t) async {
      await t.tap(k('enc-unlock').first);
      await t.pump();
    }

    // Hides 'a', with or without showing it again, then lets the wait end.
    for (final again in [false, true]) {
      final how = again ? 'hidden and shown again' : 'hidden';

      Future<void> run(WidgetTester t, {void Function()? release}) async {
        expect(c.enterFocusView('b'), isTrue);
        if (again) c.leaveFocusView();
        release?.call();
        await t.pumpAndSettle();
        expect(k('enc-passphrase-dialog'), findsNothing);
        expect(state('a'), _closed);
        expect(module.session.isEmpty, isTrue);
        c.leaveFocusView();
        await t.pumpAndSettle();
        expect(state('a'), _closed);
        expect(k('enc-unlocking'), findsNothing);
        expect(k('enc-unlock'), findsNWidgets(2), reason: 'the box can be unlocked again');
        expect(shown('alpha'), findsNothing);
      }

      testWidgets('the passphrase dialog, $how', (t) async {
        await pump(t, held: false);
        await press(t);
        await t.pumpAndSettle();
        await t.enterText(k('enc-passphrase'), _pass);
        final field = t.state<EditableTextState>(
          find.descendant(of: k('enc-passphrase'), matching: find.byType(EditableText)),
        );
        final submit = t.widget<FilledButton>(k('enc-ok')).onPressed!;
        await run(
          t,
          release: () {
            expect(field.widget.controller.text, isEmpty, reason: 'cleared at once');
            submit();
          },
        );
        expect(debugSealCounters.derivations, 0);
      });

      testWidgets('the passphrase dialog before its first frame, $how', (t) async {
        await pump(t, held: false);
        t.widget<TextButton>(k('enc-unlock').first).onPressed!();
        await run(t);
        expect(debugSealCounters.derivations, 0);
      });

      testWidgets('the biometric question, $how', (t) async {
        access.remember = true;
        await pump(t, held: false);
        access.stored[rememberKeyName(a.scope, a.kdf)] = List.of((await fakeKek(_pass, a.kdf)).bytes);
        final gate = access.authGate = Completer<void>();
        await press(t);
        expect(access.authentications, 1);
        await run(t, release: gate.complete);
        expect(access.lastRead, everyElement(0), reason: 'the key read is overwritten');
      });

      testWidgets('the read of the remembered key, $how', (t) async {
        access.remember = true;
        await pump(t, held: false);
        access.stored[rememberKeyName(a.scope, a.kdf)] = List.of((await fakeKek(_pass, a.kdf)).bytes);
        final gate = access.readGate = Completer<void>();
        await press(t);
        await run(t, release: gate.complete);
        expect(access.authentications, 0);
        expect(access.lastRead, everyElement(0));
      });

      testWidgets('the derivation, $how', (t) async {
        await pump(t, held: false);
        final gate = deriveGate = Completer<void>();
        await press(t);
        await t.pumpAndSettle();
        await t.enterText(k('enc-passphrase'), _pass);
        await t.tap(k('enc-ok'));
        await t.pumpAndSettle();
        expect(k('enc-unlocking'), findsOneWidget);
        await run(t, release: gate.complete);
      });
    }

    testWidgets('the passphrase dialog goes away in a hidden window too', (t) async {
      await pump(t, held: false);
      await press(t);
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      c.enterFocusView('b');
      for (var i = 0; i < 10 && WidgetsBinding.instance.hasScheduledFrame; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(k('enc-passphrase-dialog'), findsNothing);
    });

    testWidgets('hidden during the write of the remembered key it closes, and opens when shown', (t) async {
      access.remember = true;
      await pump(t, held: false);
      final gate = access.writeGate = Completer<void>();
      await press(t);
      await t.pumpAndSettle();
      await t.enterText(k('enc-passphrase'), _pass);
      await t.tap(k('enc-remember'));
      await t.tap(k('enc-ok'));
      await t.pumpAndSettle();
      expect(state('a'), _open);
      await hide(t);
      gate.complete();
      await t.pumpAndSettle();
      expect(state('a'), _closed);
      await leave(t);
      expect(state('a'), _open);
    });

    testWidgets('Lock all during the derivation takes "Unlocking…" away', (t) async {
      await pump(t, held: false);
      final gate = deriveGate = Completer<void>();
      await press(t);
      await t.pumpAndSettle();
      await t.enterText(k('enc-passphrase'), _pass);
      await t.tap(k('enc-ok'));
      await t.pumpAndSettle();
      access.lockAllNow();
      await t.pumpAndSettle();
      expect(k('enc-unlocking'), findsNothing);
      gate.complete();
      await t.pumpAndSettle();
      expect(k('enc-unlocking'), findsNothing);
      expect(state('a'), _closed);
      expect(k('enc-unlock'), findsNWidgets(2));
    });
  });

  group('what happens to a hidden box', () {
    testWidgets('locked by hand first, it stays locked', (t) async {
      await pump(t);
      t.widget<IconButton>(k('enc-lock').first).onPressed!();
      await t.pumpAndSettle();
      expect(state('a'), _closed);
      await hide(t);
      await leave(t);
      expect(state('a'), _closed);
      expect(state('b'), _open);
    });

    testWidgets('Lock all while hidden: it stays locked, even with the key back', (t) async {
      await pump(t);
      await hide(t, 'n');
      access.lockAllNow();
      await putKek();
      await t.pumpAndSettle();
      await leave(t);
      expect(state('a'), _closed);
      expect(state('b'), _closed);
    });

    testWidgets('a synced body is shown and not sealed again', (t) async {
      await pump(t);
      await hide(t);
      replace(a.withBody(sealBodyFor(aKey, a, 'theirs')));
      final text = raw('a');
      await t.pumpAndSettle();
      expect(state('a'), _closed);
      await leave(t);
      expect(shown('theirs'), findsOneWidget);
      nothingCommitted('a', text);
    });

    EncryptedBoxData rewrapped(SecretKeyData kek, KdfParams kdf) => a.withWrap(
      scope: 'binder:x',
      kdf: kdf,
      wrap: wrapDataKey(kek, aKey.bytes, scope: 'binder:x', kid: a.kid, kdf: kdf),
    );

    testWidgets('rewrapped, it opens with the key of its new scope', (t) async {
      await pump(t);
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      final kek = await fakeKek('another passphrase', kdf);
      module.session.put('binder:x', kdf, kek);
      await hide(t);
      replace(rewrapped(kek, kdf));
      await leave(t);
      expect(state('a'), _open);
      expect(shown('alpha'), findsOneWidget);
    });

    testWidgets('rewrapped to a scope with no key here, it stays locked and asks nothing', (t) async {
      await pump(t);
      final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
      await hide(t);
      replace(rewrapped(await fakeKek('another passphrase', kdf), kdf));
      await leave(t);
      expect(state('a'), _closed);
      expect(k('enc-passphrase-dialog'), findsNothing);
    });

    testWidgets('another box under its id stays locked, and its own body coming back doesn\'t open it', (t) async {
      await pump(t);
      final (other, _) = await sealedData(passphrase: _pass, kdf: a.kdf, inner: noteInner('other'));
      await hide(t);
      replace(other);
      await t.pumpAndSettle();
      await leave(t);
      expect(state('a'), _closed);
      await hide(t);
      replace(a, rev: 'r-back');
      await t.pumpAndSettle();
      await leave(t);
      expect(state('a'), _closed);
    });

    testWidgets('deleted by a sync, it leaves nothing', (t) async {
      await pump(t);
      await hide(t);
      c.applyExternal(c.page.removeNode('a'), save: false);
      await t.pumpAndSettle();
      await leave(t);
      expect(c.page.node('a'), isNull);
      expect(state('a'), isNull);
      expect(shown('alpha'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('its type disallowed: no editor when it is shown', (t) async {
      await pump(t);
      await hide(t, 'n');
      c.disallowedTypes = {encryptedBoxTypeId};
      await t.pumpAndSettle();
      await leave(t);
      expect(state('a'), isNull);
      expect(shown('alpha'), findsNothing);
      nothingCommitted('a', raw('a'));
    });

    testWidgets('the module switched off: no editor when it is shown', (t) async {
      await pump(t);
      await hide(t, 'n');
      modules.setEnabled(encryptedBoxTypeId, false);
      await leave(t);
      expect(state('a'), isNull);
      expect(shown('alpha'), findsNothing);
    });

    testWidgets('a settled conflict: it opens with the version kept', (t) async {
      await pump(t);
      final theirs = encryptedRecord('a', a.withBody(sealBodyFor(aKey, a, 'theirs')), rev: 'r-theirs');
      c.applyExternal(
        c.page.replaceNode(
          record('a').withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'Laptop')),
        ),
        save: false,
      );
      await t.pumpAndSettle();
      await hide(t);
      c.resolveKeepTheirs('a');
      await t.pumpAndSettle();
      expect(state('a'), _closed);
      final text = raw('a');
      await leave(t);
      expect(c.hasConflicts, isFalse);
      expect(shown('theirs'), findsOneWidget);
      nothingCommitted('a', text);
    });

    testWidgets('a damaged body: locked, with why, and nothing committed', (t) async {
      await pump(t);
      await hide(t);
      final good = sealBodyFor(aKey, a, 'theirs');
      final bytes = unb64(good.cipherText);
      bytes[bytes.length - 1] ^= 1;
      replace(a.withBody(SealedField.read({...good.json, 'c': b64(bytes)})));
      final text = raw('a');
      await leave(t);
      expect(state('a'), _closed);
      expect(k('enc-damaged'), findsOneWidget);
      nothingCommitted('a', text);
    });

    testWidgets('another controller under the canvas: it stays locked there', (t) async {
      await pump(t);
      await hide(t);
      final page = c.page;
      c = CanvasController(page, modules, onChanged: saved.add);
      await show(t, c);
      expect(state('a'), _closed);
      expect(c.focusViewId, isNull);
      // It follows the new one: what it hides closes.
      await t.tap(k('enc-unlock').first);
      await t.pumpAndSettle();
      expect(state('a'), _open);
      expect(c.enterFocusView('b'), isTrue);
      expect(state('a'), _closed);
    });

    testWidgets('the page goes: nothing is left and nothing throws', (t) async {
      await pump(t);
      await hide(t);
      await t.pumpWidget(const SizedBox());
      c.leaveFocusView();
      await t.pump();
      expect(state('a'), isNull);
      expect(noteLiveCount('a'), 0);
      expect(t.takeException(), isNull);
    });

    testWidgets('its scope\'s key gone: it stays locked and asks nothing', (t) async {
      await pump(t);
      await hide(t);
      module.session.remove(a.scope, a.kdf);
      await leave(t);
      expect(state('a'), _closed);
      expect(k('enc-passphrase-dialog'), findsNothing);
      expect(debugSealCounters.derivations, 0);
    });
  });

  group('switching', () {
    testWidgets('a, b and a again with no frame between: one is open at a time', (t) async {
      await pump(t);
      expect(c.enterFocusView('a'), isTrue);
      expect(state('b'), _closed);
      expect(c.enterFocusView('b'), isTrue);
      expect(state('a'), _closed);
      expect(c.enterFocusView('a'), isTrue);
      await t.pumpAndSettle();
      expect(state('a'), _open);
      expect(state('b'), _closed);
      await leave(t);
      expect(state('a'), _open);
      expect(state('b'), _open);
    });

    testWidgets('hidden and shown before the next frame: a fresh editor, no undo', (t) async {
      await pump(t);
      final editor = await edit(t, 'a');
      await editor.insertTextAtCurrentSelection(' typed');
      final text = raw('a');
      c.enterFocusView('b');
      expect(state('a'), _closed);
      c.leaveFocusView();
      expect(state('a'), _closed);
      await t.pumpAndSettle();
      expect(state('a'), _open);
      expect(shown('alpha words typed'), findsOneWidget);
      expect(find.byType(AppFlowyEditor), findsNothing);
      // The editor that ended changes nothing any more.
      expect(editor.isDisposed, isTrue);
      nothingCommitted('a', text);
    });

    testWidgets('the box an ended editor was given commits nothing once it is open again', (t) async {
      await pump(t);
      final stale = t.widgetList<NoteEditorView>(find.byType(NoteEditorView)).firstWhere((v) => v.box.boxId == 'a').box;
      await hide(t);
      await leave(t);
      expect(state('a'), _open);
      final text = raw('a');
      stale.commit(NoteData(noteDoc('stale')));
      nothingCommitted('a', text);
      expect(sealedText('a', aKey), isNot(contains('stale')));
    });

    testWidgets('it opens once however often the canvas tells its listeners', (t) async {
      await pump(t);
      await hide(t);
      for (var i = 0; i < 3; i++) {
        c.select('b');
        c.enterFocusView('b');
        await t.pump();
      }
      final before = debugSealCounters.decryptions;
      c.leaveFocusView();
      c.select('b');
      c.select(null);
      await t.pumpAndSettle();
      expect(state('a'), _open);
      expect(debugSealCounters.decryptions - before, 2, reason: 'its data key and its body');
    });

    testWidgets('mounted while hidden, it opens when it is shown', (t) async {
      await pump(t, without: true);
      expect(c.enterFocusView('b'), isTrue);
      await t.pumpAndSettle();
      final before = debugSealCounters.decryptions;
      c.applyExternal(c.page.insertNode(encryptedRecord('a', a)), save: false);
      await t.pumpAndSettle();
      expect(state('a'), _closed);
      expect(debugSealCounters.decryptions, before);
      await leave(t);
      expect(state('a'), _open);
    });

    testWidgets('mounted while hidden on a read-only canvas, it stays locked', (t) async {
      await pump(t, without: true, readOnly: true);
      expect(c.enterFocusView('b'), isTrue);
      await t.pumpAndSettle();
      c.applyExternal(c.page.insertNode(encryptedRecord('a', a)), save: false);
      await t.pumpAndSettle();
      await leave(t);
      expect(state('a'), _closed);
    });

    testWidgets('a read-only view the user opened comes back, still read-only', (t) async {
      await pump(t, readOnly: true);
      expect(state('a'), _closed);
      await t.tap(k('enc-unlock').first);
      await t.pumpAndSettle();
      expect(state('a'), _open);
      final text = raw('a');
      await hide(t);
      await leave(t);
      expect(state('a'), _open);
      expect(shown('alpha'), findsOneWidget);
      await t.tap(shown('alpha'));
      await frames(t);
      expect(t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editable, isFalse);
      nothingCommitted('a', text);
    });

    testWidgets('a body this build can\'t edit comes back as Editable on other devices', (t) async {
      await pump(t, inner: bodyPlaintext('noted.future', 1, '{"x":1}'));
      expect(k('enc-other-type'), findsOneWidget);
      final text = raw('a');
      await hide(t);
      expect(find.byKey(const ValueKey('enc-other-type'), skipOffstage: false), findsNothing);
      await leave(t);
      expect(k('enc-other-type'), findsOneWidget);
      nothingCommitted('a', text);
    });

    testWidgets('a view drawn for an export never opens, hidden or not', (t) async {
      (a, aKey) = await sealedData(passphrase: _pass, inner: noteInner(marker));
      await putKek();
      for (final hidden in [true, false]) {
        await t.pumpWidget(
          MaterialApp(
            theme: notedThemeData(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (context) => module.hostBuild(
                  context,
                  BoxBinding(
                    boxId: 'a',
                    data: a,
                    bounds: const Rect.fromLTWH(0, 0, 360, 120),
                    readOnly: true,
                    autoHeight: false,
                    autofocus: false,
                    commit: (_) => fail('an offscreen view never commits'),
                    requestBounds: (_) {},
                    offscreen: true,
                    hidden: hidden,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pump();
        expect(k('enc-locked'), findsOneWidget);
        expect(state('a'), _closed);
      }
    });
  });

  group('copies and dialogs of the box hidden', () {
    Future<EditorState> selected(WidgetTester t) async {
      await pump(t);
      final editor = await edit(t, 'a');
      editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 5));
      await t.pump();
      return editor;
    }

    for (final cut in [false, true]) {
      testWidgets('a waiting ${cut ? 'Cut' : 'copy'} is dropped and nothing is deleted', (t) async {
        await selected(t);
        final text = raw('a');
        final gate = access.secureCopyGate = Completer<void>();
        await ctrl(t, cut ? LogicalKeyboardKey.keyX : LogicalKeyboardKey.keyC);
        expect(access.secureCopyAsks, 1);
        c.enterFocusView('b');
        gate.complete();
        await t.pumpAndSettle();
        expect(access.copies, isEmpty);
        expect(access.answers, [false]);
        await leave(t);
        expect(shown('alpha words'), findsOneWidget);
        nothingCommitted('a', text);
      });
    }

    testWidgets('a copy already sent stays on the clipboard for its own time', (t) async {
      await selected(t);
      final sent = access.sentGate = Completer<void>();
      await ctrl(t, LogicalKeyboardKey.keyC);
      expect(access.copies, ['alpha']);
      await hide(t);
      sent.complete();
      await t.pumpAndSettle();
      expect(access.answers, [true]);
      expect(access.secureCopyClears, 0);
    });

    testWidgets('the link dialog closes', (t) async {
      await selected(t);
      await ctrl(t, LogicalKeyboardKey.keyK);
      await t.enterText(k('link-address'), 'https://decrypted.example/addr');
      await hide(t);
      expect(k('link-address'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(shown('decrypted.example'), findsNothing);
    });

    testWidgets('the equation dialog closes', (t) async {
      await pump(
        t,
        inner: bodyPlaintext(
          'noted.note',
          1,
          jsonEncode({
            'document': {
              'type': 'page',
              'children': [
                {
                  'type': 'math_equation',
                  'data': {'formula': 'SECRETX'},
                },
              ],
            },
          }),
        ),
      );
      await t.tap(find.byType(MathView).first);
      await frames(t, 6);
      expect(k('math-source'), findsOneWidget);
      await hide(t);
      expect(k('math-source'), findsNothing);
      expect(shown('SECRETX'), findsNothing);
    });
  });

  // On iOS and Android the editor applies typed text from a 10 ms timer.
  group('typed text still waiting in the editor', () {
    const length = 'alpha words'.length;

    // As the platform does: the line it was given last, with the space before it.
    void send(WidgetTester t, String text, int caret) => t.testTextInput.updateEditingValue(
      TextEditingValue(
        text: '${(t.testTextInput.editingState!['text'] as String)[0]}$text',
        selection: TextSelection.collapsed(offset: caret + 1),
      ),
    );

    final twoLines = {
      'document': {
        'type': 'page',
        'children': [
          for (final s in ['alpha words', 'second line'])
            {
              'type': 'paragraph',
              'data': {
                'delta': [
                  {'insert': s},
                ],
              },
            },
        ],
      },
    };

    // Runs [body] as on [platform]. Reset in the test body: the binding checks
    // the override before tear-downs run.
    Future<void> as(TargetPlatform platform, Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      final edits = <String, ({String text, int caret, List<String> kept})>{
        'an insertion': (text: 'alpha words!', caret: length + 1, kept: ['alpha words!']),
        'a deletion': (text: 'alpha word', caret: length - 1, kept: ['alpha word"']),
      };
      edits.forEach((what, typed) {
        testWidgets('$what is sealed as another box is shown (${platform.name})', (t) async {
          await as(platform, () async {
            await pump(t);
            await edit(t, 'a');
            final before = raw('a');
            send(t, typed.text, typed.caret);
            expect(raw('a'), before, reason: 'it waits');
            expect(c.enterFocusView('b'), isTrue);
            expect(raw('a'), isNot(before), reason: 'sealed before anything else runs');
            for (final s in typed.kept) {
              expect(sealedText('a', aKey), contains(s));
            }
            expect(state('a'), _closed);
            final sealed = raw('a');
            await t.pumpAndSettle();
            await leave(t);
            expect(shown(typed.text), findsOneWidget);
            nothingCommitted('a', sealed);
          });
        });
      });

      final ends = <String, void Function(WidgetTester t)>{
        'Lock all': (_) => access.lockAllNow(),
        'the box\'s own Lock': (t) => t.widget<IconButton>(k('enc-lock').first).onPressed!(),
      };
      ends.forEach((how, end) {
        testWidgets('it is sealed on $how (${platform.name})', (t) async {
          await as(platform, () async {
            await pump(t);
            await edit(t, 'a');
            send(t, 'alpha words!', length + 1);
            end(t);
            expect(state('a'), _closed);
            expect(sealedText('a', aKey), contains('alpha words!'));
            final sealed = raw('a');
            await t.pumpAndSettle();
            nothingCommitted('a', sealed);
          });
        });
      });
    }

    testWidgets('a replacement is sealed', (t) async {
      await as(TargetPlatform.android, () async {
        await pump(t);
        final editor = await edit(t, 'a');
        editor.selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 5));
        await t.pump();
        send(t, 'omega words', 5);
        c.enterFocusView('b');
        expect(sealedText('a', aKey), contains('omega words'));
        expect(state('a'), _closed);
        await t.pumpAndSettle();
      });
    });

    testWidgets('typing over a selection of two paragraphs is sealed', (t) async {
      await as(TargetPlatform.android, () async {
        await pump(t, inner: bodyPlaintext('noted.note', 1, jsonEncode(twoLines)));
        final editor = await edit(t, 'a');
        editor.selection = Selection(start: Position(path: [0], offset: 6), end: Position(path: [1], offset: 7));
        await t.pump();
        final value = t.testTextInput.editingState!;
        final text = value['text'] as String;
        final from = value['selectionBase'] as int;
        final to = value['selectionExtent'] as int;
        final (start, end) = from < to ? (from, to) : (to, from);
        t.testTextInput.updateEditingValue(
          TextEditingValue(
            text: text.replaceRange(start, end, 'X'),
            selection: TextSelection.collapsed(offset: start + 1),
          ),
        );
        c.enterFocusView('b');
        expect(sealedText('a', aKey), contains('alpha Xline'));
        expect(sealedText('a', aKey), isNot(contains('second')));
        expect(state('a'), _closed);
        await t.pumpAndSettle();
      });
    });

    // Selected in 'alpha words', what stands in its place once typed over, and
    // the caret.
    final overs = <String, ({int from, int to, String typed})>{
      'a longer text that starts with it': (from: 0, to: 5, typed: 'alphabet'),
      'a longer text that ends with it': (from: 0, to: 5, typed: 'the alpha'),
      'a longer text with it in the middle': (from: 0, to: 5, typed: 'an alphabet'),
      'a longer text without it': (from: 0, to: 5, typed: 'epsilon'),
      'its first letters': (from: 0, to: 5, typed: 'al'),
      'its last letters': (from: 0, to: 5, typed: 'pha'),
      'a shorter text': (from: 0, to: 5, typed: 'xy'),
      'a text as long': (from: 0, to: 5, typed: 'omega'),
      'the same text': (from: 0, to: 5, typed: 'alpha'),
      'at the end, a longer text that starts with it': (from: 6, to: 11, typed: 'wordsmith'),
      'the whole line twice': (from: 0, to: 11, typed: 'alpha wordsalpha words'),
      'no selection, at the start': (from: 0, to: 0, typed: 'x'),
      'no selection, a letter as the one before': (from: 5, to: 5, typed: 'a'),
      'no selection, at the end': (from: 11, to: 11, typed: '!'),
    };
    overs.forEach((what, over) {
      testWidgets('typed over the selection, the text is what the keyboard shows: $what', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          final editor = await edit(t, 'a');
          editor.selection = Selection(
            start: Position(path: [0], offset: over.from),
            end: Position(path: [0], offset: over.to),
          );
          await t.pump();
          final text = 'alpha words'.replaceRange(over.from, over.to, over.typed);
          send(t, text, over.from + over.typed.length);
          c.enterFocusView('b');
          expect(sealedText('a', aKey), contains('"$text"'));
          expect(state('a'), _closed);
          await t.pumpAndSettle();
        });
      });
    });

    // The platform has 'words\nsecond l' selected in the joined text.
    for (final typed in ['w', 'word', 'X', 'long text', '']) {
      testWidgets('"$typed" over a selection of two paragraphs replaces it whole', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t, inner: bodyPlaintext('noted.note', 1, jsonEncode(twoLines)));
          final editor = await edit(t, 'a');
          editor.selection = Selection(start: Position(path: [0], offset: 6), end: Position(path: [1], offset: 8));
          await t.pump();
          send(t, 'alpha ${typed}ine', 6 + typed.length);
          c.enterFocusView('b');
          expect(sealedText('a', aKey), contains('"alpha ${typed}ine"'));
          expect(sealedText('a', aKey), isNot(contains('second')));
          expect(state('a'), _closed);
          await t.pumpAndSettle();
        });
      });
    }

    // The sealed lines, null for a block without text.
    List<String?> sealedLines() {
      final body = jsonDecode(sealedText('a', aKey)) as Map;
      final children = ((((body['data'] ?? body) as Map)['document']) as Map)['children'] as List;
      return [
        for (final b in children.cast<Map<dynamic, dynamic>>())
          b['type'] == 'divider'
              ? null
              : [for (final op in ((b['data'] as Map?)?['delta'] as List?) ?? const []) (op as Map)['insert']].join(),
      ];
    }

    testWidgets('Enter is sealed as a new line', (t) async {
      await as(TargetPlatform.android, () async {
        await pump(t);
        await edit(t, 'a');
        send(t, 'alpha words\n', length + 1);
        send(t, 'alpha words\nx', length + 2);
        c.enterFocusView('b');
        expect(sealedLines(), ['alpha words', 'x']);
        await t.pumpAndSettle();
      });
    });

    testWidgets('Enter over a selection of two paragraphs is sealed as a new line', (t) async {
      await as(TargetPlatform.android, () async {
        await pump(t, inner: bodyPlaintext('noted.note', 1, jsonEncode(twoLines)));
        final editor = await edit(t, 'a');
        editor.selection = Selection(start: Position(path: [0], offset: 6), end: Position(path: [1], offset: 7));
        await t.pump();
        send(t, 'alpha \nline', 7);
        c.enterFocusView('b');
        expect(sealedLines(), ['alpha ', 'line']);
        await t.pumpAndSettle();
      });
    });

    testWidgets('typed on a selected divider, it is sealed on a line below it', (t) async {
      await as(TargetPlatform.android, () async {
        final divided = {
          'document': {
            'type': 'page',
            'children': [
              ...(twoLines['document']!['children']! as List).take(1),
              {'type': 'divider'},
            ],
          },
        };
        await pump(t, inner: bodyPlaintext('noted.note', 1, jsonEncode(divided)));
        final editor = await edit(t, 'a');
        editor.selection = Selection(start: Position(path: [1]), end: Position(path: [1], offset: 1));
        await t.pump();
        send(t, 'new', 3);
        c.enterFocusView('b');
        expect(sealedLines(), ['alpha words', null, 'new']);
        await t.pumpAndSettle();
      });
    });

    testWidgets('typed and taken back within the wait, nothing is sealed', (t) async {
      await as(TargetPlatform.android, () async {
        await pump(t);
        await edit(t, 'a');
        final text = raw('a');
        send(t, 'alpha words!', length + 1);
        send(t, 'alpha words', length);
        c.enterFocusView('b');
        nothingCommitted('a', text);
        await t.pumpAndSettle();
        nothingCommitted('a', text);
        await leave(t);
        expect(shown('alpha words!'), findsNothing);
        expect(shown('alpha words'), findsOneWidget);
      });
    });

    // Every way the waiting text is sealed, with the record changed under the
    // editor and no frame between.
    final closes = <String, void Function(WidgetTester t)>{
      'another box is shown': (_) => c.enterFocusView('b'),
      'Lock all': (_) => access.lockAllNow(),
      'the box\'s own Lock': (t) => t.widget<IconButton>(k('enc-lock').first).onPressed!(),
    };
    closes.forEach((how, close) {
      testWidgets('a synced body not built yet is never written over: $how', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          await edit(t, 'a');
          send(t, 'alpha words!', length + 1);
          replace(a.withBody(sealBodyFor(aKey, a, 'theirs')));
          final synced = raw('a');
          close(t);
          expect(state('a'), _closed);
          nothingCommitted('a', synced);
          await t.pumpAndSettle();
          nothingCommitted('a', synced);
          expect(record('a').rev, 'r-next');
          expect(sealedText('a', aKey), contains('theirs'));
          expect(shown('alpha words!'), findsNothing);
        });
      });

      testWidgets('another box synced under its id is never written over: $how', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          await edit(t, 'a');
          send(t, 'alpha words!', length + 1);
          final (other, _) = await sealedData(passphrase: _pass, kdf: a.kdf, inner: noteInner('other'));
          replace(other);
          final synced = raw('a');
          close(t);
          nothingCommitted('a', synced);
          await t.pumpAndSettle();
          nothingCommitted('a', synced);
        });
      });

      testWidgets('moved, or rewrapped, and not built yet, it is sealed with that kept: $how', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          await edit(t, 'a');
          send(t, 'alpha words!', length + 1);
          final kdf = KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
          final kek = await fakeKek('another passphrase', kdf);
          final wrap = wrapDataKey(kek, aKey.bytes, scope: 'binder:x', kid: a.kid, kdf: kdf);
          replace(a.withWrap(scope: 'binder:x', kdf: kdf, wrap: wrap));
          c.applyExternal(
            c.page.replaceNode(record('a').withBounds(const Bounds(140, 120, 360, 120))),
            save: false,
          );
          close(t);
          expect(state('a'), _closed);
          expect(sealedText('a', aKey), contains('alpha words!'));
          final kept = storedData(c.page, 'a');
          expect(kept.scope, 'binder:x');
          expect(kept.wrap, wrap);
          expect(record('a').bounds.x, 140);
          await t.pumpAndSettle();
        });
      });
    });

    // Every way an editor generation ends. Before the frame that takes the
    // editor away, nothing it held back is left to apply (R-8).
    group('nothing waits once the generation ended:', () {
      void theirs() => replace(a.withBody(sealBodyFor(aKey, a, 'theirs')));

      Future<void> ends(
        WidgetTester t,
        FutureOr<void> Function() end, {
        void Function()? first,
        bool frame = true,
      }) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          final editor = await edit(t, 'a');
          await editor.insertTextAtCurrentSelection('?');
          await t.pump();
          expect(editor.undoManager.undoStack.isNonEmpty, isTrue);
          final service = t.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService
              as NonDeltaTextInputService;
          final signal = t
              .widgetList<NoteEditorView>(find.byType(NoteEditorView))
              .firstWhere((v) => v.box.boxId == 'a')
              .options
              .lockSignal!;

          final timers = <Timer>[];
          runZoned(
            () => service.updateEditingValue(
              const TextEditingValue(text: ' alpha words', selection: TextSelection.collapsed(offset: length + 1)),
            ),
            zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, d, f) {
                final timer = parent.createTimer(zone, d, f);
                timers.add(timer);
                return timer;
              },
            ),
          );
          expect(timers.single.isActive, isTrue, reason: 'the deletion waits');

          // Runs right after the editor's own listener, in the same call.
          var ended = 0;
          final left = <String>[];
          void check() {
            ended++;
            if (timers.single.isActive) left.add('the timer');
            if (service.currentTextEditingValue != null) left.add('the text');
            if (service.takeWaitingInput().isNotEmpty) left.add('the input');
            if (!editor.isDisposed &&
                (editor.undoManager.undoStack.isNonEmpty || editor.undoManager.redoStack.isNonEmpty)) {
              left.add('the history');
            }
          }

          signal.addListener(check);
          first?.call();
          await end();
          if (frame) await t.pump();
          expect(ended, 1);
          expect(left, isEmpty);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        });
      }

      final closes = <String, void Function(WidgetTester t)>{
        'another box is shown': (_) => c.enterFocusView('b'),
        'Lock all': (_) => access.lockAllNow(),
        'the box\'s own Lock': (t) => t.widget<IconButton>(k('enc-lock').first).onPressed!(),
      };
      closes.forEach((how, close) {
        testWidgets('$how, the seal refused', (t) async {
          await ends(t, () => close(t), first: theirs, frame: false);
        });

        // The same with the timer let run, as the platform would.
        testWidgets('$how, the seal refused, and the wait passes with no frame', (t) async {
          await as(TargetPlatform.android, () async {
            await pump(t);
            final editor = await edit(t, 'a');
            send(t, 'alpha word', length - 1);
            theirs();
            close(t);
            await t.binding.delayed(const Duration(milliseconds: 30));
            expect(editor.isDisposed, isFalse, reason: 'no frame has run');
            expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), 'alpha words');
            expect(editor.undoManager.undoStack.isEmpty, isTrue);
            expect(t.testTextInput.hasAnyClients, isFalse, reason: 'the keyboard reaches it no more');
            await t.pumpAndSettle();
          });
        });
      });

      testWidgets('its body is replaced', (t) async => ends(t, theirs));

      testWidgets('its body is replaced by a damaged one', (t) async {
        await ends(t, () {
          final good = sealBodyFor(aKey, a, 'theirs');
          final bytes = unb64(good.cipherText);
          bytes[bytes.length - 1] ^= 1;
          replace(a.withBody(SealedField.read({...good.json, 'c': b64(bytes)})));
        });
        expect(k('enc-damaged'), findsOneWidget);
      });

      testWidgets('another box comes under its id', (t) async {
        await ends(t, () async {
          final (other, _) = await sealedData(passphrase: _pass, kdf: a.kdf, inner: noteInner('other'));
          replace(other);
        });
      });

      testWidgets('hidden by the build', (t) async {
        await ends(t, () async {
          c = CanvasController(c.page, modules, onChanged: saved.add);
          expect(c.enterFocusView('b'), isTrue);
          await show(t, c);
        });
        expect(state('a'), _closed);
      });

      testWidgets('its type is disallowed', (t) async => ends(t, () => c.disallowedTypes = {encryptedBoxTypeId}));

      testWidgets('it is deleted by a sync', (t) async {
        await ends(t, () => c.applyExternal(c.page.removeNode('a'), save: false));
      });

      testWidgets('the page goes', (t) async => ends(t, () => t.pumpWidget(const SizedBox())));
    });

    final dropped = <String, Future<void> Function(WidgetTester t)>{
      'the page goes': (t) => t.pumpWidget(const SizedBox()),
      'a synced body replaces the note': (t) async =>
          replace(a.withBody(sealBodyFor(aKey, a, 'theirs'))),
      'another box comes under its id': (t) async {
        final (other, _) = await sealedData(passphrase: _pass, kdf: a.kdf, inner: noteInner('other'));
        replace(other);
      },
    };
    dropped.forEach((how, end) {
      testWidgets('it is dropped, never committed, when $how', (t) async {
        await as(TargetPlatform.android, () async {
          await pump(t);
          await edit(t, 'a');
          send(t, 'alpha words!', length + 1);
          // Taken before the end: a commit while it runs changes them. A synced
          // record is what stays, from when it comes.
          final before = record('a');
          saved.clear();
          await end(t);
          if (how == 'the page goes') expect(record('a'), same(before));
          final (text, rev) = (raw('a'), record('a').rev);
          await t.pump();
          await frames(t);
          expect(raw('a'), text);
          expect(record('a').rev, rev);
          if (how == 'the page goes') expect(saved, isEmpty);
          nothingCommitted('a', text);
          expect(shown('alpha words!'), findsNothing);
          expect(t.takeException(), isNull);
        });
      });
    });
  });
}
