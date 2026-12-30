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
import 'dart:ui' as ui;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderImage;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_box_note/src/note_editor_state.dart' show NoteEditorState;
import 'package:noted_box_note/src/private_image.dart' show PrivateImageSteps, debugSteps;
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
  _heldWholeTests();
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

  Future<void> open(WidgetTester t, List<BoxRecord> boxes, {String pageId = 'p'}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    canvas = CanvasController(pageOf(boxes, id: pageId), modules, onChanged: (_) {});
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

    // A U+0000 ends a Windows clipboard text, so the copy would lose what
    // follows it and a Cut would delete it (R-2 of the discovery review); a lone
    // surrogate becomes U+FFFD on the channel (reviewer 3 of the verification).
    const heldRefusal = 'This text can’t be copied from an encrypted box';
    // (A lone surrogate can't be shown by the editor at all, so it is tested on the
    // function and on the clipboard, not through a widget.)
    for (final (what, bad) in [('a null character', 'first\u0000second')]) {
      for (final cut in [true, false]) {
        testWidgets('${cut ? 'Ctrl+X' : 'Ctrl+C'} on text with $what copies nothing, deletes nothing and says why', (t) async {
          final (data, _) = await sealed(_innerOf([_para(bad)]));
          await open(t, [encryptedRecord('e', data)]);
          await unlock(t);
          final editor = await edit(t);
          await select(t, editor, [0], 0, [0], 12);
          await ctrl(t, cut ? LogicalKeyboardKey.keyX : LogicalKeyboardKey.keyC);
          await settle(t);
          await frames(t);
          expect(access.secureCopyAsks, 0, reason: 'never asked');
          expect(access.copies, isEmpty);
          expect(text(editor), bad);
          expect(find.text(heldRefusal), findsOneWidget);
        });
      }
    }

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

      // The same revision with other content (R-1 of the discovery review: a
      // merge takes a replacement as the local content was unchanged, and it
      // can keep the revision).
      void applyRemoteSameRev() {
        canvas.applyExternal(
          canvas.page.replaceNode(encryptedRecord('e', data.withBody(remoteBody), rev: 'r-e')),
          save: false,
        );
      }

      testWidgets('a same-revision replacement, then the Cut key event before the rebuild frame: refused, nothing copied', (t) async {
        await setUpSync(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        applyRemoteSameRev();
        press(t, editor, cut: true);
        await settle(t);
        expect(access.copies, isEmpty, reason: 'refused before it copies');
        expect(storedData(canvas.page, 'e').body, remoteBody, reason: 'the synced version was not written over');
        await frames(t);
        expect(find.text('The note changed. Cut again.'), findsOneWidget);
        expect(find.textContaining('remote line', findRichText: true), findsOneWidget);
      });

      testWidgets('a Cut waits, a same-revision replacement applies, the copy succeeds before a frame: nothing is deleted or committed', (t) async {
        await setUpSync(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        final gate = access.secureCopyGate = Completer<void>();
        press(t, editor, cut: true);
        applyRemoteSameRev();
        gate.complete();
        await settle(t);
        expect(storedData(canvas.page, 'e').body, remoteBody, reason: 'the synced version was not written over');
        await frames(t);
        expect(find.textContaining('remote line', findRichText: true), findsOneWidget);
      });

      testWidgets('a record with no revision and unchanged data can be cut from', (t) async {
        (data, dataKey) = await sealedText('secret words');
        await open(t, [encryptedRecord('e', data).withLayoutRestored(null, rev: null, baseRev: null)]);
        await unlock(t);
        final editor = await edit(t);
        await select(t, editor, [0], 0, [0], 6);
        await ctrl(t, LogicalKeyboardKey.keyX);
        await settle(t);
        expect(access.copies, ['secret']);
        expect(text(editor), ' words');
      });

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
      final gate = access.sentGate = Completer<void>();
      press(t, editor, cut: true);
      access.lockAllNow();
      gate.complete();
      await settle(t);
      expect(access.copies, ['secret'], reason: 'the copy was sent before the lock');
      expect(access.answers, [true], reason: 'and it answered success: only the lock stops the delete');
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
      expect(access.cancelCalls, contains(access.askOrigins.first), reason: 'the old generation cancelled its waiting copy');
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

      // The shared copy handler refuses what the clipboard can't hold, so the
      // dialogs show the message too (VR-1).
      for (final (what, bad) in [('a null character', 'a\u0000b')]) {
        testWidgets('a copy in the link dialog of text with $what is refused with the message', (t) async {
          final field = await openDialog(t);
          await t.enterText(k('link-address'), bad);
          await t.pump();
          field.widget.controller.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
          await ctrl(t, LogicalKeyboardKey.keyC);
          await settle(t);
          await frames(t);
          expect(access.secureCopyAsks, 0, reason: 'never asked');
          expect(access.copies, isEmpty);
          expect(find.text('This text can’t be copied from an encrypted box'), findsOneWidget);
        });
      }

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

    // The same box id on a page saved as a copy (R-5 of the discovery review):
    // the page id goes with the box id to the copy and to the Lock.
    testWidgets('the copy and the Lock carry the page id with the box id', (t) async {
      final (data, _) = await sealedText('secret words');
      await open(t, [encryptedRecord('a', data)], pageId: 'copy-of-p');
      await unlock(t);
      final editor = await edit(t);
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyC);
      await settle(t);
      expect(access.copyBoxIds, ['a']);
      expect(access.copyPageIds, ['copy-of-p']);
      t.widget<IconButton>(k('enc-lock')).onPressed!();
      await t.pumpAndSettle();
      expect(access.clearBoxIds, ['a']);
      expect(access.clearPageIds, ['copy-of-p']);
    });

    // The fake cancels by both ids, as the app's clipboard does (VR-2).
    testWidgets('the same box id on another page: its Lock cancels nothing here', (t) async {
      final gate = access.secureCopyGate = Completer<void>();
      final here = access.secureCopy('here', origin: Object(), boxId: 'a', pageId: 'one');
      access.clearBoxCopy(boxId: 'a', pageId: 'two');
      gate.complete();
      expect(await here, isTrue, reason: 'page two\'s Lock did not cancel page one\'s copy');
      access.secureCopyGate = Completer<void>();
      final again = access.secureCopy('again', origin: Object(), boxId: 'a', pageId: 'one');
      access.clearBoxCopy(boxId: 'a', pageId: 'one');
      access.secureCopyGate!.complete();
      expect(await again, isFalse, reason: 'its own page\'s Lock cancelled it');
    });
  });

  // ------------------------------------------------ retired Cuts (R-8)

  testWidgets('a Cut whose copy failed no longer waits', (t) async {
    final (data, _) = await sealedText('secret words');
    await open(t, [encryptedRecord('e', data)]);
    await unlock(t);
    final editor = await edit(t);
    access.copySucceeds = false;
    for (var i = 0; i < 3; i++) {
      await select(t, editor, [0], 0, [0], 6);
      await ctrl(t, LogicalKeyboardKey.keyX);
      await settle(t);
    }
    expect(text(editor), 'secret words', reason: 'a failed copy keeps the text');
    expect((editor as NoteEditorState).debugWaitingCuts, 0);
  });

  // ------------------------- the editor's end signal reaches its images

  group('an image of an unlocked box stops with the editor generation (RV-2)', () {
    late _Gated steps;

    setUp(() {
      steps = _Gated();
      debugSteps = steps;
    });
    tearDown(() => debugSteps = const PrivateImageSteps());

    Future<void> real(WidgetTester t, [int ms = 300]) async {
      await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await t.pump();
    }

    Future<EncryptedBoxData> imageBox() async {
      final (data, _) = await sealed(_innerOf([
        {'type': 'image', 'data': {'url': _png, 'align': 'center', 'width': 40.0}},
        _para('secret words'),
      ]));
      return data;
    }

    for (final end in ['Lock all', 'a quiet lock (another key id)', 'Focus view on another box']) {
      testWidgets('guard: a decode held at its codec step takes no frame step after $end', (t) async {
        final data = await imageBox();
        final (beside, _) = await sealedText('beside');
        steps.gates['codec'] = Completer<void>();
        await open(t, [encryptedRecord('e', data), encryptedRecord('f', beside, y: 600)]);
        await unlock(t);
        await real(t);
        expect(steps.asked, ['buffer', 'descriptor', 'codec'], reason: 'the decode waits at the codec');
        if (end == 'Lock all') {
          access.lockAllNow();
        } else if (end == 'Focus view on another box') {
          expect(canvas.enterFocusView('f'), isTrue);
        } else {
          final (other, _) = await sealedText('another box');
          canvas.applyExternal(canvas.page.replaceNode(encryptedRecord('e', other, rev: 'r-next')), save: false);
        }
        await t.pump();
        steps.gates['codec']!.complete();
        await real(t);
        expect(steps.asked, ['buffer', 'descriptor', 'codec'], reason: 'no frame is asked for after the end');
      });
    }

    testWidgets('Lock all empties the shown image before the next frame', (t) async {
      final data = await imageBox();
      await open(t, [encryptedRecord('e', data)]);
      await unlock(t);
      for (var i = 0; i < 5 && find.byType(RawImage).evaluate().isEmpty; i++) {
        await real(t, 300);
        await frames(t, 2);
      }
      final render = t.renderObject<RenderImage>(find.byType(RawImage));
      expect(render.image, isNotNull);
      access.lockAllNow();
      expect(render.image, isNull, reason: 'before any frame');
    });
  });

  // ------------------------------- a held equation copy (5h) never reaches

  testWidgets('a copy held in the equation dialog never reaches the channel after another key id replaces the box (5h)', (t) async {
    final (data, _) = await sealed(_innerOf([
      _para('secret words'),
      {'type': 'math_equation', 'data': {'formula': 'x^2'}},
    ]));
    await open(t, [encryptedRecord('e', data)]);
    await unlock(t);
    await edit(t);
    await t.tap(find.byType(MathView).first);
    await frames(t);
    expect(k('math-source'), findsOneWidget);
    final field = t.state<EditableTextState>(find.descendant(of: k('math-source'), matching: find.byType(EditableText)));
    field.widget.controller.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    final gate = access.secureCopyGate = Completer<void>();
    await ctrl(t, LogicalKeyboardKey.keyC);
    expect(access.secureCopyAsks, 1, reason: 'the copy is held');
    final (other, _) = await sealedText('another box');
    canvas.applyExternal(canvas.page.replaceNode(encryptedRecord('e', other, rev: 'r-next')), save: false);
    await frames(t);
    gate.complete();
    await settle(t);
    await frames(t, 2);
    expect(access.copies, isEmpty, reason: 'the held copy never reached the channel');
  });
}

/// The decode steps, each holding its result until its gate opens, recording
/// the steps asked for.
class _Gated extends PrivateImageSteps {
  final Map<String, Completer<void>> gates = {};
  final List<String> asked = [];

  Future<T> _gated<T>(String step, Future<T> real) async {
    asked.add(step);
    final result = await real;
    await gates[step]?.future;
    return result;
  }

  @override
  Future<ui.ImmutableBuffer> buffer(Uint8List bytes) => _gated('buffer', super.buffer(bytes));

  @override
  Future<ui.ImageDescriptor> descriptor(ui.ImmutableBuffer buffer) => _gated('descriptor', super.descriptor(buffer));

  @override
  Future<ui.Codec> codec(ui.ImageDescriptor descriptor) => _gated('codec', super.codec(descriptor));

  @override
  Future<ui.FrameInfo> frame(ui.Codec codec) => _gated('frame', super.frame(codec));
}

void _heldWholeTests() {
  test('textHeldWhole: a null character or a lone surrogate is not held whole', () {
    expect(textHeldWhole('plain text'), isTrue);
    expect(textHeldWhole(''), isTrue);
    expect(textHeldWhole('a pair \u{1F600} stays'), isTrue);
    expect(textHeldWhole('first\u0000second'), isFalse);
    expect(textHeldWhole('first\ud800second'), isFalse, reason: 'a lone high surrogate');
    expect(textHeldWhole('first\udc00second'), isFalse, reason: 'a lone low surrogate');
    expect(textHeldWhole('ends\ud800'), isFalse);
    expect(textHeldWhole('\udc00\ud800'), isFalse, reason: 'reversed');
  });
}
