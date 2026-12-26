// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3, the text itself: once an encrypted box locks or goes away, no string
// with its text is reachable from anywhere in the Dart heap, whatever holds it (a
// Delta, the decoded note, a text field, a paragraph on screen, a closure).
// editor_released_test.dart is the same for the editor.
//
// Not seen here: text past the first 128 characters of a string, text as bytes, and
// what the engine and the platform keep outside the Dart heap.

import 'dart:convert';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_canvas/noted_canvas.dart';

import 'heap_text.dart';
import 'support.dart';

Object? pinned; // the positive control

// Words made at run time and kept as numbers: as strings, the test itself would hold
// the text it looks for.
class _Word {
  _Word(Random random) : _units = [for (var i = 0; i < 10; i++) 97 + random.nextInt(26)];

  final List<int> _units;

  String get text => String.fromCharCodes(_units);

  bool isIn(String s) {
    for (var i = 0; i + _units.length <= s.length; i++) {
      var n = 0;
      while (n < _units.length && s.codeUnitAt(i + n) == _units[n]) {
        n++;
      }
      if (n == _units.length) return true;
    }
    return false;
  }
}

void main() {
  final random = Random();
  late _Word stored, address, formula, cell, typed, field;
  late FakeEncryptedAccess access;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;

  setUp(() {
    [stored, address, formula, cell, typed, field] = [for (var i = 0; i < 6; i++) _Word(random)];
    debugAllowWeakKdf = true;
    addTearDown(() => debugAllowWeakKdf = false);
    pinned = null;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
  });

  Finder k(String id) => find.byKey(ValueKey(id));
  EditorState ed(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, Object?> para(List<Object?> delta) => {'type': 'paragraph', 'data': {'delta': delta}};

  String inner() => bodyPlaintext('noted.note', 1, jsonEncode({
    'document': {'type': 'page', 'children': [
      para([
        {'insert': stored.text},
        {'insert': ' link', 'attributes': {'href': 'https://${address.text}.example'}},
      ]),
      {'type': 'math_equation', 'data': {'formula': formula.text}},
      {
        'type': 'table',
        'data': {'colsLen': 1, 'rowsLen': 1, 'colDefaultWidth': 80.0, 'rowDefaultHeight': 40.0, 'colMinimumWidth': 40.0, 'borderWidth': 2.0},
        'children': [
          {'type': 'table/cell', 'data': {'colPosition': 0, 'rowPosition': 0}, 'children': [para([{'insert': cell.text}])]},
        ],
      },
    ]},
  }));

  // An unlocked box with the caret in its first line.
  Future<CanvasController> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final (data, _) = await sealedData(passphrase: 'first passphrase', inner: inner());
    final c = CanvasController(pageOf([encryptedRecord('e', data)]), modules, onChanged: (_) {});
    await t.pumpWidget(MaterialApp(
      theme: notedThemeData(Brightness.light),
      localizationsDelegates: noteLocalizationsDelegates,
      home: Scaffold(body: PageCanvas(key: key, controller: c)),
    ));
    await t.pumpAndSettle();
    await t.tap(k('enc-unlock'));
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), 'first passphrase');
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
    await t.tapAt(t.getTopLeft(find.textContaining(stored.text, findRichText: true)) + const Offset(20, 8));
    await frames(t);
    expect(ed(t).selection, isNotNull);
    return c;
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
  }

  Future<void> type(WidgetTester t) async {
    await ed(t).insertTextAtCurrentSelection(typed.text);
    await frames(t);
  }

  // Where the box's text is still held.
  List<String> held() {
    final words = [stored, address, formula, cell, typed, field];
    // The decrypted JSON is known by its start too, in two parts: whole, it would be
    // found in this test's own code.
    bool isBody(String s) => s.startsWith('{"type":') && s.startsWith('"noted.note"', 8);
    return heldStrings((s) => isBody(s) || words.any((w) => w.isIn(s)));
  }

  Future<void> expectNoText(WidgetTester t) async {
    await t.pumpAndSettle();
    await frames(t);
    expect(find.byType(AppFlowyEditor), findsNothing);
    // As for the editor: the test binding's own frame records.
    await t.pump(const Duration(seconds: 2));
    // What stands in for the platform keeps what it was told.
    t.testTextInput
      ..log.clear()
      ..editingState = null;
    access.copies.clear();
    expect(held(), isEmpty);
  }

  final ends = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'lock all': (t, c) async => access.lockAllNow(),
    'the box\'s own Lock': (t, c) async => t.widget<IconButton>(k('enc-lock')).onPressed!(),
    'the box deleted': (t, c) async => c.delete('e'),
    'a page switch': (t, c) => t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(key: key, controller: CanvasController(pageOf([], id: 'q'), modules, onChanged: (_) {})),
        ),
      ),
    ),
  };

  final scenarios = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'typing in a table': (t, c) async {
      ed(t).selection = Selection.collapsed(Position(path: [2, 0, 0]));
      await frames(t);
      await type(t);
    },
    'a word being composed': (t, c) async {
      t.testTextInput.updateEditingValue(
        TextEditingValue(
          text: ' ${typed.text}',
          selection: const TextSelection.collapsed(offset: 11),
          composing: const TextRange(start: 1, end: 11),
        ),
      );
      await frames(t);
    },
    'undo and redo': (t, c) async {
      await type(t);
      await ctrl(t, LogicalKeyboardKey.keyZ);
      await ctrl(t, LogicalKeyboardKey.keyY);
    },
    'a copy of a selection': (t, c) async {
      ed(t).selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 10));
      await frames(t);
      await ctrl(t, LogicalKeyboardKey.keyC);
      expect(access.copies, isNotEmpty);
    },
    'the link dialog open, an address typed in it': (t, c) async {
      await ctrl(t, LogicalKeyboardKey.keyK);
      await t.enterText(find.descendant(of: k('link-address'), matching: find.byType(EditableText)), field.text);
      await t.pump();
    },
    'the equation dialog open, a formula typed in it': (t, c) async {
      await t.tap(find.byType(MathView).first);
      await frames(t);
      await t.enterText(find.descendant(of: k('math-source'), matching: find.byType(EditableText)), field.text);
      await t.pump();
    },
    'typing in Focus view': (t, c) async {
      expect(c.enterFocusView('e'), isTrue);
      await frames(t);
      ed(t).selection = Selection.collapsed(Position(path: [0], offset: 10));
      await type(t);
    },
  };

  ends.forEach((how, end) {
    testWidgets('no text of the box is left after typing, then $how', (t) async {
      final c = await open(t);
      await type(t);
      await end(t, c);
      await expectNoText(t);
    });
  });

  scenarios.forEach((name, run) {
    testWidgets('no text of the box is left after lock all: $name', (t) async {
      final c = await open(t);
      await run(t, c);
      access.lockAllNow();
      await expectNoText(t);
    });
  });

  // Each holds the text without the editor.
  final holders = <String, Object? Function(EditorState editor)>{
    'a Delta': (editor) => editor.document.root.children.first.delta,
    'a string': (editor) => editor.document.root.children.first.delta!.toPlainText(),
    'the document': (editor) => editor.document,
    'a closure': (editor) {
      final text = editor.document.root.children.first.delta!.toPlainText();
      return () => text.length;
    },
    'the undo history': (editor) => editor.undoManager,
  };
  holders.forEach((name, hold) {
    testWidgets('control: text held by $name after the lock is found', (t) async {
      await open(t);
      await type(t);
      pinned = hold(ed(t));
      access.lockAllNow();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      t.testTextInput
        ..log.clear()
        ..editingState = null;
      final where = held();
      expect(where, isNotEmpty);
      expect(where, everyElement(isNot(contains('ObjectPool'))), reason: 'text of the test itself');
      pinned = null;
    });
  });
}
