// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Insert > Table and Insert > Equation: what they do to the line the caret is
// in, and notes whose stored text an earlier version damaged.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';

import 'note_editor_support.dart';

void main() {
  /// Every op stored in the note is an insert.
  void expectOnlyInserts(NotePage p) {
    void walk(Object? v) {
      if (v is Map) {
        final delta = v['delta'];
        if (delta is List) {
          for (final op in delta) {
            expect((op as Map).keys, contains('insert'), reason: '$delta');
          }
        }
        v.values.forEach(walk);
      } else if (v is List) {
        v.forEach(walk);
      }
    }

    walk(jsonDecode(p.stored));
  }

  Future<void> insert(NotePage p, String command) async {
    await p.command(command);
    if (command == NoteCommands.insertEquation) {
      await p.t.enterText(find.byType(EditableText).last, 'x');
      await p.t.tap(find.text('Done').last);
      await p.frames();
    }
  }

  for (final (what, command, type) in [
    (' table', NoteCommands.insertTable, 'table'),
    ('n equation', NoteCommands.insertEquation, 'math_equation'),
  ]) {
    testWidgets('inserting a$what leaves the words after a slash in the line', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['red and/or blue', 'end']);
      await p.edit([0], 15);
      await insert(p, command);
      expect(p.blocks[0].delta!.toPlainText(), 'red and/or blue');
      expect(p.blocks[1].type, type);
      expectOnlyInserts(p);
    }, variant: onWindows);

    testWidgets('inserting a$what on an empty line stores only inserts', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['above', '']);
      await p.edit([1]);
      await insert(p, command);
      expect(p.blocks[1].type, type);
      expect(p.stored, isNot(contains('"delete"')));
      expectOnlyInserts(p);
    }, variant: onWindows);

    testWidgets('inserting a$what with a divider selected puts it below the divider', (t) async {
      final p = NotePage(t);
      await p.pump([block('paragraph', text: 'one'), block('divider'), block('paragraph', text: 'end')]);
      await p.edit();
      p.editor.selection = Selection.single(path: [1], startOffset: 0, endOffset: 1);
      await p.frames();
      await insert(p, command);
      expect([for (final n in p.blocks.take(3)) n.type], ['paragraph', 'divider', type]);
      expect(p.blocks.last.delta!.toPlainText(), 'end');
    }, variant: onWindows);

    testWidgets('inserting a$what with text selected puts it after that text', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['one two three', 'middle', 'end']);
      await p.edit();
      p.editor.selection = Selection.single(path: [0], startOffset: 4, endOffset: 7);
      await p.frames();
      await insert(p, command);
      expect(p.blocks[0].delta!.toPlainText(), 'one two three');
      expect(p.blocks[1].type, type);

      // Over several lines, also when they were selected upwards.
      final last = p.blocks.length - 1;
      p.editor.selection = Selection(start: Position(path: [last], offset: 2), end: Position(path: [last - 1], offset: 1));
      await p.frames();
      await insert(p, command);
      expect(p.blocks[last].delta!.toPlainText(), 'end');
      expect(p.blocks[last + 1].type, type);
      expect(p.text, allOf(contains('one two three'), contains('middle')));
    }, variant: onWindows);
  }

  testWidgets('inserting a table from a cell puts it below the table', (t) async {
    final p = NotePage(t);
    await p.pump([
      tableBlock([
        ['Tap', 'Sink'],
      ]),
      block('paragraph', text: 'end'),
    ]);
    await p.edit([0, 0, 0]);
    p.editor.selection = Selection.single(path: [0, 0, 0], startOffset: 0, endOffset: 3);
    await p.frames();
    await insert(p, NoteCommands.insertTable);
    expect([for (final n in p.blocks) n.type], ['table', 'table', 'paragraph']);
    expect(p.editor.getNodeAtPath([0, 0])!.children, hasLength(1));
    expect(p.editor.selection, Selection.collapsed(Position(path: [1, 0, 0])));
    expect(p.text, contains('Tap | Sink'));
  }, variant: onWindows);

  // Where each needs a line made for it first.
  for (final (where, selection) in [
    ('a cell', Selection.collapsed(Position(path: [1, 0, 0], offset: 2))),
    ('a selected divider', Selection.single(path: [2], startOffset: 0, endOffset: 1)),
    ('a selected table', Selection.single(path: [1], startOffset: 0, endOffset: 1)),
  ]) {
    for (final (what, command) in [('table', NoteCommands.insertTable), ('equation', NoteCommands.insertEquation)]) {
      testWidgets('one Undo takes back one $what inserted from $where', (t) async {
        final p = NotePage(t);
        await p.pump([
          block('paragraph', text: 'one'),
          tableBlock([
            ['Tap', 'Sink'],
          ]),
          block('divider'),
          block('paragraph', text: 'end'),
        ]);
        await p.edit();
        String shape() => jsonEncode(p.editor.document.toJson());
        await LateEngine(t).type('x');
        await t.pump(const Duration(seconds: 1));
        final before = shape();
        final after = <String>[];
        for (var i = 0; i < 2; i++) {
          p.editor.selection = selection;
          await p.frames();
          await insert(p, command);
          await t.pump(const Duration(seconds: 1));
          after.add(shape());
        }
        expect({before, ...after}, hasLength(3));

        // The typed text before them is a step of its own.
        for (final want in [after.first, before]) {
          p.editor.undoManager.undo();
          await p.frames();
          await t.pump(const Duration(seconds: 1));
          expect(shape(), want);
        }
        p.editor.undoManager.redo();
        await p.frames();
        expect(shape(), after.first);
      }, variant: onWindows);
    }
  }

  testWidgets(r'$$ and a space on a line puts the equation in that line', (t) async {
    final p = NotePage(t);
    await p.pumpLines(['above', '', 'below']);
    await p.edit([1]);
    await LateEngine(t).type(r'$$ ');
    await p.frames();
    expect([for (final n in p.blocks) n.type], ['paragraph', 'math_equation', 'paragraph', 'paragraph']);
    expect(p.blocks[0].delta!.toPlainText(), 'above');
  }, variant: onWindows);

  test('a deletion or a format past the end of a line stores only its text', () async {
    final editor = EditorState(
      document: Document.fromJson({
        'document': {
          'type': 'page',
          'children': [block('paragraph', text: 'abc'), block('paragraph', text: '')],
        },
      }),
    );
    addTearDown(editor.dispose);
    final [a, b] = editor.document.root.children;
    // As deleteText and formatText queue them: their range checks are asserts,
    // which the release build leaves out.
    await editor.apply(
      editor.transaction
        ..addDeltaToComposeMap(
          a,
          Delta()
            ..retain(2)
            ..delete(5),
        )
        ..addDeltaToComposeMap(b, Delta()..retain(3, attributes: {'bold': true})),
    );
    expect(a.attributes['delta'], [
      {'insert': 'ab'},
    ]);
    expect(b.attributes['delta'], isEmpty);
  });

  group('a note with a stored delete or retain', () {
    final damaged = [
      block('paragraph', text: 'above'),
      block(
        'paragraph',
        data: {
          'delta': [
            {'delete': 1},
          ],
        },
      ),
      block(
        'paragraph',
        data: {
          'delta': [
            {'retain': 2},
            {'insert': 'words'},
            {'delete': 1},
          ],
        },
      ),
    ];

    test('reads as its text', () {
      const codec = NoteCodec();
      final data = codec.decode(
        {
          'document': {'type': 'page', 'children': damaged},
        },
        1,
      );
      expect(codec.snapshotText(data), 'above\n\nwords');
    });

    testWidgets('shows and takes typing, and keeps what is not edited as stored', (t) async {
      final p = NotePage(t);
      await p.pump(damaged);
      expect(t.takeException(), isNull);
      final before = p.stored;
      await p.edit();
      expect(p.blocks[1].delta, isEmpty);
      expect(p.blocks[2].delta!.toPlainText(), 'words');
      expect(p.stored, before);

      // An edit of another line leaves the damaged ones as they were stored.
      await LateEngine(t).type('x');
      await p.frames();
      final children = ((jsonDecode(p.stored) as Map)['document'] as Map)['children'] as List;
      expect((children[0] as Map)['data'], {
        'delta': [
          {'insert': 'xabove'},
        ],
      });
      expect(jsonEncode([children[1], children[2]]), jsonEncode([damaged[1], damaged[2]]));

      // An edit of a damaged line leaves only its text.
      await p.caret([2], 5);
      await LateEngine(t).type('!');
      await p.caret([1], 0);
      await LateEngine(t).type('n');
      await p.key(LogicalKeyboardKey.enter);
      expectOnlyInserts(p);
      expect(p.text, startsWith('xabove\nn\n'));
      expect(p.text, endsWith('words!'));
    }, variant: onWindows);
  });
}
