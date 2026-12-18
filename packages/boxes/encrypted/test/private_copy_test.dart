// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3 (run 2026-12-18-01, task 2; decisions 0009, 0010, 0247, 0267,
// 0289): nothing of a secure copy or a Cut outlives the editor generation that
// made it, and a Cut acts only on what its copy holds, on the document that is
// still current.
//
// R1 (Cut only what the copy holds, on the current document), R2 (one lifetime
// per editor generation), R5 (a box's own Lock clears that box's copy).

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

const _pass = 'first passphrase';
const _refusal = 'Only text can be cut from an encrypted box';

// A 1 x 1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

Map<String, Object?> _para(Object text, {Map<String, Object?>? attributes}) => {
  'type': 'paragraph',
  'data': {
    'delta': text is List
        ? text
        : [
            {'insert': text, 'attributes': ?attributes},
          ],
  },
};

String _innerOf(List<Object?> children, {String type = 'noted.note'}) =>
    bodyPlaintext(type, 1, jsonEncode({'document': {'type': 'page', 'children': children}}));

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule module;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  late CanvasController canvas;
  late List<MethodCall> platform;

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    module = EncryptedModule(access: access, derive: fakeDerive);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(module);
    platform = [];
  });

  Finder k(String id) => find.byKey(ValueKey(id));

  Future<void> frames(WidgetTester t, [int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  // Lets pending futures finish without drawing a frame.
  Future<void> settle(WidgetTester t) => t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));

  Future<void> open(WidgetTester t, List<BoxRecord> boxes) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    canvas = CanvasController(pageOf(boxes), modules, onChanged: (_) {});
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(key: key, controller: canvas)),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> unlock(WidgetTester t, {int index = 0}) async {
    await t.tap(k('enc-unlock').at(index));
    await t.pumpAndSettle();
    if (find.byKey(const ValueKey('enc-passphrase')).evaluate().isNotEmpty) {
      await t.enterText(k('enc-passphrase'), _pass);
      await t.tap(k('enc-ok'));
      await t.pumpAndSettle();
    }
  }

  EditorState editorOf(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  // Puts the box into its editor (a click at its first line).
  Future<EditorState> edit(WidgetTester t, {int index = 0}) async {
    if (find.byType(AppFlowyEditor).evaluate().isEmpty) {
      await t.tapAt(t.getTopLeft(find.byType(NoteEditorView).at(index)) + const Offset(20, 14));
      await frames(t);
    }
    return editorOf(t);
  }

  Future<void> select(WidgetTester t, EditorState editor, List<int> from, int fromOffset, List<int> to, int toOffset) async {
    editor.selection = Selection(
      start: Position(path: from, offset: fromOffset),
      end: Position(path: to, offset: toOffset),
    );
    await t.pump();
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(k);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t, 2);
  }

  // The editor's own copy or cut handler, called without a frame (a key event
  // that arrives before the next frame).
  KeyEventResult press(WidgetTester t, EditorState editor, {required bool cut}) {
    final events = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).commandShortcutEvents;
    final event = events.firstWhere((e) => e.key == (cut ? cutCommand.key : copyCommand.key));
    return event.handler(editor);
  }

  String text(EditorState e, [int index = 0]) => e.getNodeAtPath([index])!.delta!.toPlainText();

  Future<(EncryptedBoxData, SecretKeyData)> sealed(String inner) => sealedData(passphrase: _pass, inner: inner);

  Future<(EncryptedBoxData, SecretKeyData)> sealedText(String body) => sealed(noteInner(body));

  // ---------------------------------------------------------------- R1

  group('Cut only what the copy holds (R1)', () {
    final refused = <String, ({List<Object?> doc, List<int> to, int toOffset, int length})>{
      'an image': (
        doc: [
          _para('before'),
          {'type': 'image', 'data': {'url': _png, 'align': 'center', 'width': 40.0}},
          _para('after'),
        ],
        to: [2],
        toOffset: 5,
        length: 3,
      ),
      'a block equation': (
        doc: [
          _para('before'),
          {'type': 'math_equation', 'data': {'formula': 'x^2'}},
          _para('after'),
        ],
        to: [2],
        toOffset: 5,
        length: 3,
      ),
      'a divider': (
        doc: [
          _para('before'),
          {'type': 'divider'},
          _para('after'),
        ],
        to: [2],
        toOffset: 5,
        length: 3,
      ),
      'a table': (
        doc: [
          _para('before'),
          {
            'type': 'table',
            'data': {'colsLen': 1, 'rowsLen': 1, 'colDefaultWidth': 80.0, 'rowDefaultHeight': 40.0, 'colMinimumWidth': 40.0, 'borderWidth': 2.0},
            'children': [
              {
                'type': 'table/cell',
                'data': {'colPosition': 0, 'rowPosition': 0},
                'children': [_para('abc')],
              },
            ],
          },
        ],
        to: [1, 0, 0],
        toOffset: 3,
        length: 2,
      ),
      'an inline equation': (
        doc: [
          _para([
            {'insert': 'see '},
            {'insert': r'$', 'attributes': {'formula': 'x^2'}},
            {'insert': ' end'},
          ]),
        ],
        to: [0],
        toOffset: 9,
        length: 1,
      ),
      'a mention': (
        doc: [
          _para([
            {'insert': 'see '},
            {
              'insert': r'$',
              'attributes': {'mention': {'type': 'page', 'page_id': 'p1'}},
            },
            {'insert': ' end'},
          ]),
        ],
        to: [0],
        toOffset: 9,
        length: 1,
      ),
      'a link': (
        doc: [
          _para([
            {'insert': 'go', 'attributes': {'href': 'https://example.test/'}},
            {'insert': ' now'},
          ]),
        ],
        to: [0],
        toOffset: 6,
        length: 1,
      ),
      'a mixed selection': (
        doc: [
          _para('plain text'),
          _para('linked', attributes: {'href': 'https://example.test/'}),
        ],
        to: [1],
        toOffset: 6,
        length: 2,
      ),
    };

    refused.forEach((name, c) {
      testWidgets('Ctrl+X on $name copies nothing, deletes nothing and says why', (t) async {
        final (data, _) = await sealed(_innerOf(c.doc));
        await open(t, [encryptedRecord('e', data)]);
        await unlock(t);
        final editor = await edit(t);
        final before = jsonEncode(editor.document.toJson());
        await select(t, editor, [0], 0, c.to, c.toOffset);
        await ctrl(t, LogicalKeyboardKey.keyX);
        await settle(t);
        await frames(t, 2);
        expect(access.secureCopyAsks, 0, reason: 'nothing was sent to the secure copy');
        expect(access.copies, isEmpty);
        expect(jsonEncode(editor.document.toJson()), before, reason: 'nothing was deleted');
        expect(find.text(_refusal), findsOneWidget);
        expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
      });
    });

    testWidgets('guard: plain bold text copies, then a Cut deletes it', (t) async {
      final (data, _) = await sealed(_innerOf([
        _para([
          {'insert': 'secret', 'attributes': {'bold': true}},
          {'insert': ' words'},
        ]),
      ]));
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyX);
      await settle(t);
      expect(access.copies, ['secret']);
      expect(text(editor), ' words');
      expect(find.text(_refusal), findsNothing);
    });

    testWidgets('guard: after typing, a Cut still deletes', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      editor.selection = Selection.collapsed(Position(path: [0], offset: 12));
      await t.pump();
      await editor.insertTextAtCurrentSelection('!');
      await frames(t, 2);
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyX);
      await settle(t);
      expect(access.copies, ['secret']);
      expect(text(editor), ' words!');
    });

    testWidgets('guard: Ctrl+C on a mixed selection copies its text only', (t) async {
      final (data, _) = await sealed(_innerOf([
        _para('before'),
        {'type': 'image', 'data': {'url': _png, 'align': 'center', 'width': 40.0}},
        _para('after'),
      ]));
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      final before = jsonEncode(editor.document.toJson());
      await select(t, editor, [0], 0, [2], 5);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copies, ['before\nafter']);
      expect(jsonEncode(editor.document.toJson()), before);
    });

    testWidgets('guard: Ctrl+C on an image alone has no text, so nothing is copied', (t) async {
      final (data, _) = await sealed(_innerOf([
        _para('before'),
        {'type': 'image', 'data': {'url': _png, 'align': 'center', 'width': 40.0}},
      ]));
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [1], 0, [1], 1);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.secureCopyAsks, 0);
      expect(access.copies, isEmpty);
    });

    testWidgets('two Cuts of the same word while the clipboard waits: only the first deletes', (t) async {
      final (data, _) = await sealed(_innerOf([
        _para([
          {'insert': 'go'},
          {'insert': 'go', 'attributes': {'href': 'https://example.test/'}},
        ]),
      ]));
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 2);
      final gate = access.secureCopyGate = Completer<void>();
      expect(press(t, editor, cut: true), KeyEventResult.handled);
      expect(press(t, editor, cut: true), KeyEventResult.handled);
      expect(access.secureCopyAsks, 2);
      gate.complete();
      await settle(t);
      await frames(t, 2);
      expect(text(editor), 'go', reason: 'one word is left: the second Cut deleted nothing');
      final left = editor.getNodeAtPath([0])!.delta!.toJson();
      expect(jsonEncode(left), contains('href'), reason: 'the linked word is the one that stayed');
    });

    testWidgets('a formatting change while a Cut waits revokes it', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      final gate = access.secureCopyGate = Completer<void>();
      press(t, editor, cut: true);
      await editor.toggleAttribute('bold');
      gate.complete();
      await settle(t);
      await frames(t, 2);
      expect(access.copies, ['secret'], reason: 'the copy was made');
      expect(text(editor), 'secret words', reason: 'only the token refuses this Cut');
    });

    // A layout-only change gives the record a new rev and keeps its data: the
    // editor still shows what the record holds, so a Cut deletes (R1, B1).
    group('a layout-only change is a build, not a replacement', () {
      Future<EditorState> laidOut(WidgetTester t) async {
        final (data, _) = await sealedText('secret words');
        final record = encryptedRecord(
          'e',
          data,
        ).withLayoutRestored(RawJson.encode({'mode': 'test'}), rev: 'r-e', baseRev: null);
        await open(t, [record]);
        await unlock(t);
        return edit(t);
      }

      testWidgets('after a drag of a box that has a layout, a Cut deletes the text', (t) async {
        final editor = await laidOut(t);
        canvas.beginGesture('e');
        canvas.updateGesture('e', const Bounds(140, 120, 360, 120));
        canvas.endGesture('e');
        await frames(t);
        expect(canvas.page.node('e'), isA<BoxRecord>().having((b) => b.rev, 'rev', isNot('r-e')));
        await select(t, editor, [0], 0, [0], 6);
        await ctrl(t, LogicalKeyboardKey.keyX);
        await settle(t);
        expect(access.copies, ['secret']);
        expect(text(editor), ' words');
      });

      testWidgets('after the undo of that drag, a Cut deletes the text', (t) async {
        final editor = await laidOut(t);
        canvas.beginGesture('e');
        canvas.updateGesture('e', const Bounds(140, 120, 360, 120));
        canvas.endGesture('e');
        await frames(t);
        canvas.undo();
        await frames(t);
        await select(t, editor, [0], 0, [0], 6);
        await ctrl(t, LogicalKeyboardKey.keyX);
        await settle(t);
        expect(access.copies, ['secret']);
        expect(text(editor), ' words');
      });
    });

    group('against a sync', () {
      late EncryptedBoxData data;
      late SecretKeyData dataKey;
      late SealedField remoteBody;

      Future<void> setUpSync(WidgetTester t) async {
        (data, dataKey) = await sealedText('secret words');
        remoteBody = sealBodyFor(dataKey, data, 'secret words and the remote line');
        await open(t, [encryptedRecord('e', data)]);
        await unlock(t);
      }

      void applyRemote() {
        canvas.applyExternal(
          canvas.page.replaceNode(encryptedRecord('e', data.withBody(remoteBody), rev: 'r-remote')),
          save: false,
        );
      }

      testWidgets('a Cut waits, the sync applies, the copy succeeds before a frame: nothing is deleted or committed', (t) async {
        await setUpSync(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        final gate = access.secureCopyGate = Completer<void>();
        press(t, editor, cut: true);
        applyRemote();
        gate.complete();
        await settle(t);
        expect(access.copies, ['secret']);
        expect(storedData(canvas.page, 'e').body, remoteBody, reason: 'the synced version was not written over');
        await frames(t);
        expect(find.textContaining('remote line', findRichText: true), findsOneWidget);
      });

      testWidgets('the sync applies, then the Cut key event comes before the rebuild frame', (t) async {
        await setUpSync(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        applyRemote();
        press(t, editor, cut: true);
        await settle(t);
        expect(access.copies, isEmpty, reason: 'a Cut on a stale document is refused before it copies');
        expect(storedData(canvas.page, 'e').body, remoteBody, reason: 'the synced version was not written over');
        await frames(t);
        expect(find.text('The note changed. Cut again.'), findsOneWidget);
        expect(find.textContaining('remote line', findRichText: true), findsOneWidget);
      });
    });

    testWidgets('a Cut in its platform call, Lock all, the call succeeds before the next frame: the document and history are untouched', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      final gate = access.secureCopyGate = Completer<void>();
      press(t, editor, cut: true);
      access.lockAllNow();
      gate.complete();
      await settle(t);
      expect(text(editor), 'secret words', reason: 'the Cut deleted nothing');
      expect(editor.undoManager.undoStack.isEmpty, isTrue, reason: 'no undo history was recreated');
      expect(editor.undoManager.redoStack.isEmpty, isTrue);
    });
  });

  // ---------------------------------------------------------------- R2

  group('a waiting copy ends with its editor generation (R2)', () {
    late EncryptedBoxData data;
    late SecretKeyData dataKey;

    Future<EditorState> waitingCopy(WidgetTester t) async {
      (data, dataKey) = await sealedText('secret words');
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      access.secureCopyGate = Completer<void>();
      await ctrl(t, LogicalKeyboardKey.keyC);
      expect(access.secureCopyAsks, 1, reason: 'the copy is waiting');
      return editor;
    }

    void replaceWith(EncryptedBoxData next) =>
        canvas.applyExternal(canvas.page.replaceNode(encryptedRecord('e', next, rev: 'r-next')), save: false);

    Future<void> release(WidgetTester t) async {
      final gate = access.secureCopyGate!;
      access.secureCopyGate = null;
      gate.complete();
      await settle(t);
      await frames(t, 2);
    }

    final ends = <String, Future<void> Function(WidgetTester t)>{
      'another key id': (t) async {
        final (other, _) = await sealedText('another box');
        replaceWith(other);
        await frames(t);
      },
      'a damaged body': (t) async {
        final good = sealBodyFor(dataKey, data, 'good');
        final bytes = unb64(good.cipherText);
        bytes[0] ^= 1;
        replaceWith(data.withBody(SealedField.read({...good.json, 'c': b64(bytes)})));
        await frames(t);
      },
      'a valid new body under the same key': (t) async {
        replaceWith(data.withBody(sealBodyFor(dataKey, data, 'new secret words')));
        await frames(t);
      },
      'an empty body': (t) async {
        replaceWith(EncryptedBoxData.create(scope: data.scope, kdf: data.kdf, kid: data.kid, wrap: data.wrap));
        await frames(t);
      },
      'an inner type this build can\'t edit': (t) async {
        replaceWith(data.withBody(sealBody(dataKey, noteInner('x', type: 'noted.other'), data.kid)));
        await frames(t);
      },
      'the box deleted': (t) async {
        canvas.delete('e');
        await frames(t);
      },
      'the page switched': (t) async {
        await t.pumpWidget(const MaterialApp(home: Scaffold()));
        await frames(t);
      },
    };
    ends.forEach((name, end) {
      testWidgets('the channel never receives the text of a copy waiting at $name', (t) async {
        await waitingCopy(t);
        await end(t);
        await release(t);
        expect(access.copies, isEmpty);
        // The end cancels the waiting copy only: a copy that is live on the
        // clipboard is kept, not cleared (only the box's own Lock and Lock all
        // clear it).
        expect(access.secureCopyClears, 0, reason: 'a quiet end must not clear the live copy');
        expect(access.clearBoxIds, isEmpty);
      });
    });

    testWidgets('after a valid new body under the same key the new editor can still copy', (t) async {
      await waitingCopy(t);
      replaceWith(data.withBody(sealBodyFor(dataKey, data, 'new secret words')));
      await frames(t);
      await release(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 3);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copies, ['new']);
    });

    testWidgets('after an inner type this build can\'t edit the new editor can still copy (5e)', (t) async {
      await waitingCopy(t);
      replaceWith(data.withBody(sealBody(dataKey, noteInner('x', type: 'noted.other'), data.kid)));
      await frames(t);
      await release(t);
      expect(access.copies, isEmpty, reason: 'the waiting copy of the old generation is gone');
      // The box shows its unsupported state; a note body replaces it again.
      replaceWith(data.withBody(sealBodyFor(dataKey, data, 'fresh start')));
      await frames(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 5);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copies, ['fresh']);
    });

    testWidgets('after an empty body the new editor can still copy', (t) async {
      await waitingCopy(t);
      replaceWith(EncryptedBoxData.create(scope: data.scope, kdf: data.kdf, kid: data.kid, wrap: data.wrap));
      await frames(t);
      await release(t);
      final editor = await edit(t);
      editor.selection = Selection.collapsed(Position(path: [0]));
      await t.pump();
      await editor.insertTextAtCurrentSelection('fresh');
      await frames(t, 2);
      await select(t, editor, [0], 0, [0], 5);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copies, ['fresh']);
    });

    testWidgets('a rewrap with an unchanged body keeps the waiting copy', (t) async {
      await waitingCopy(t);
      replaceWith(data.withWrap(scope: 'binder:b1', kdf: data.kdf, wrap: data.wrap));
      await frames(t);
      await release(t);
      expect(access.copies, ['secret']);
    });

    testWidgets('another box locking quietly does not cancel this box\'s waiting copy', (t) async {
      final (a, _) = await sealedText('first box');
      final (b, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('a', a), encryptedRecord('b', b, x: 600)]);
      await unlock(t, index: 0);
      await unlock(t, index: 0);
      final editor = await edit(t, index: 1);
      await select(t, editor, [0], 0, [0], 6);
      access.secureCopyGate = Completer<void>();
      await ctrl(t, LogicalKeyboardKey.keyC);
      expect(access.secureCopyAsks, 1);
      final (other, _) = await sealedText('replaced');
      canvas.applyExternal(canvas.page.replaceNode(encryptedRecord('a', other, rev: 'r-a2')), save: false);
      await frames(t);
      await release(t);
      expect(access.copies, ['secret']);
    });

    testWidgets('the copy shortcut sent after Lock all but before the next frame never reaches the channel', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      access.lockAllNow();
      press(t, editor, cut: false);
      press(t, editor, cut: true);
      await settle(t);
      expect(access.secureCopyAsks, 0, reason: 'no channel call');
      expect(access.copies, isEmpty);
    });

    group('a dialog of the generation', () {
      Future<EditableTextState> openDialog(WidgetTester t) async {
        (data, dataKey) = await sealedText('secret words');
        await open(t, [encryptedRecord('e', data)]);
        await unlock(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        await ctrl(t, LogicalKeyboardKey.keyK);
        expect(k('link-address'), findsOneWidget);
        await t.enterText(k('link-address'), 'https://decrypted.example/addr');
        await t.pump();
        return t.state<EditableTextState>(find.descendant(of: k('link-address'), matching: find.byType(EditableText)));
      }

      testWidgets('its copy waits, a quiet lock follows: the channel never receives the text', (t) async {
        final field = await openDialog(t);
        field.widget.controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        access.secureCopyGate = Completer<void>();
        await ctrl(t, LogicalKeyboardKey.keyC);
        expect(access.secureCopyAsks, 1);
        final (other, _) = await sealedText('another box');
        replaceWith(other);
        await frames(t);
        await release(t);
        expect(access.copies, isEmpty);
      });

      testWidgets('the equation dialog closes with the editor generation (5h)', (t) async {
        (data, dataKey) = await sealed(_innerOf([
          _para('secret words'),
          {'type': 'math_equation', 'data': {'formula': 'x^2'}},
        ]));
        await open(t, [encryptedRecord('e', data)]);
        await unlock(t);
        await edit(t);
        await t.tap(find.byType(MathView).first);
        await frames(t);
        expect(k('math-source'), findsOneWidget);
        replaceWith(data.withBody(sealBodyFor(dataKey, data, 'new secret words')));
        await frames(t);
        expect(k('math-source'), findsNothing, reason: 'the dialog closed with its generation');
      });

      testWidgets('a delayed Cut in it, then a same-key replacement: it closes, its controller is cleared and nothing is cut', (t) async {
        final field = await openDialog(t);
        final controller = field.widget.controller;
        controller.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        access.secureCopyGate = Completer<void>();
        await ctrl(t, LogicalKeyboardKey.keyX);
        expect(access.secureCopyAsks, 1);
        replaceWith(data.withBody(sealBodyFor(dataKey, data, 'new secret words')));
        await frames(t);
        expect(k('link-address'), findsNothing, reason: 'the dialog closed');
        expect(controller.text, isEmpty, reason: 'its controller was cleared');
        await release(t);
        expect(access.copies, isEmpty);
        expect(controller.text, isEmpty);
      });
    });
  });

  // ---------------------------------------------------------------- R5

  group('a box\'s own Lock clears that box\'s copy, never another box\'s (R5)', () {
    Future<void> lockByButton(WidgetTester t, {int index = 0}) async {
      t.widget<IconButton>(k('enc-lock').at(index)).onPressed!();
      await t.pumpAndSettle();
    }

    testWidgets('A\'s own Lock names A, and does not cancel B\'s waiting copy', (t) async {
      final (a, _) = await sealedText('first box');
      final (b, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('a', a), encryptedRecord('b', b, x: 600)]);
      await unlock(t, index: 0);
      await unlock(t, index: 0);
      final editor = await edit(t, index: 1);
      await select(t, editor, [0], 0, [0], 6);
      final gate = access.secureCopyGate = Completer<void>();
      await ctrl(t, LogicalKeyboardKey.keyX);
      expect(access.secureCopyAsks, 1);
      await lockByButton(t, index: 0);
      expect(access.clearBoxIds, ['a']);
      access.secureCopyGate = null;
      gate.complete();
      await settle(t);
      expect(access.copies, ['secret'], reason: 'B\'s copy was not cancelled');
    });

    testWidgets('A copies, A\'s body is replaced under the same key, A\'s Lock still names A', (t) async {
      final (data, dataKey) = await sealedText('secret words');
      await open(t, [encryptedRecord('a', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copies, ['secret']);
      expect(access.copyBoxIds, ['a']);
      canvas.applyExternal(
        canvas.page.replaceNode(encryptedRecord('a', data.withBody(sealBodyFor(dataKey, data, 'newer')), rev: 'r-a2')),
        save: false,
      );
      await frames(t);
      t.widget<IconButton>(k('enc-lock')).onPressed!();
      await t.pumpAndSettle();
      expect(access.clearBoxIds, ['a']);
    });

    testWidgets('A copies, the page is left and reopened, A\'s Lock still names A', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('a', data)]);
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copyBoxIds, ['a']);
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      await frames(t);
      await open(t, [encryptedRecord('a', data)]);
      // The scope's key of this run opens the box again by itself.
      expect(k('enc-lock'), findsOneWidget);
      t.widget<IconButton>(k('enc-lock')).onPressed!();
      await t.pumpAndSettle();
      expect(access.clearBoxIds, ['a']);
    });
  });
}
