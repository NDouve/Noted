// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// insertBlocks at random places: no letter of the note or of the paste is lost
// or moved, the caret is after the paste, and one undo takes it back.

import 'dart:convert';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/note_paste.dart';

import 'note_editor_support.dart';

String _letters(Iterable<Node> nodes) =>
    [for (final n in nodes) (n.delta?.toPlainText() ?? '') + _letters(n.children)].join().replaceAll('\n', '');

void main() {
  test('nothing is lost, the caret is after it, one undo takes it back', () async {
    for (var seed = 0; seed < 400; seed++) {
      final r = Random(seed);
      var next = 0;
      String word(String abc) => [for (var i = r.nextInt(4); i > 0; i--) abc[next++ % abc.length]].join();
      List<Object?> blocks(String abc, int n, [int depth = 0]) => [
        for (var i = 0; i < n; i++)
          switch (r.nextInt(depth > 0 ? 5 : 8)) {
            0 || 1 => block('paragraph', text: word(abc)),
            2 => block('heading', text: word(abc), data: {'level': 2}),
            3 => block('todo_list', text: word(abc), data: {'checked': true}),
            4 || 5 => block(
              'bulleted_list',
              text: word(abc),
              children: depth > 2 ? [] : blocks(abc, r.nextInt(3), depth + 1),
            ),
            6 => block('divider'),
            _ => tableBlock([
              [word(abc), word(abc)],
            ]),
          },
      ];
      final page = {
        'document': {
          'type': 'page',
          'children': [...blocks('abcdefghijklm', 1 + r.nextInt(4)), block('paragraph', text: 'z')],
        },
      };
      final editor = EditorState(document: Document.fromJson(jsonDecode(jsonEncode(page)) as Map<String, dynamic>));
      final texts = <Node>[];
      void walk(Node n) {
        if (n.delta != null) texts.add(n);
        n.children.forEach(walk);
      }

      walk(editor.document.root);
      final line = texts[r.nextInt(texts.length)];
      final offset = r.nextInt(line.delta!.length + 1);
      editor.selection = Selection.collapsed(Position(path: line.path, offset: offset));
      final inCell = line.parent!.type == 'table/cell';
      final before = jsonEncode(editor.document.toJson());
      final pasted = blocks('NOPQRSTUVWXY', 1 + r.nextInt(4));
      final reason = 'seed $seed: $before at ${line.path}:$offset paste ${jsonEncode(pasted)}';

      final old = _letters(editor.document.root.children);
      await insertBlocks(editor, pasted);
      final now = _letters(editor.document.root.children);
      final source = Document.fromJson(
        jsonDecode(
          jsonEncode({
            'document': {'type': 'page', 'children': pasted},
          }),
        ) as Map<String, dynamic>,
      );
      final sent = _letters(source.root.children);
      final fills = inCell && pasted.length == 1 && (pasted.single! as Map)['type'] == 'table';
      if (!fills) {
        expect(now.replaceAll(RegExp('[A-Z]'), ''), old, reason: reason);
        expect(now.replaceAll(RegExp('[a-z]'), ''), sent, reason: reason);
      }
      final caret = editor.selection!.end;
      final at = editor.getNodeAtPath(caret.path);
      expect(at?.delta, isNotNull, reason: reason);
      expect(caret.offset, lessThanOrEqualTo(at!.delta!.length), reason: reason);
      if (!inCell) {
        final all = <Node>[];
        void collect(Node n) {
          all.add(n);
          n.children.forEach(collect);
        }

        collect(editor.document.root);
        final upTo = all.takeWhile((n) => !identical(n, at)).map((n) => n.delta?.toPlainText() ?? '').join();
        final left = upTo + at.delta!.toPlainText().substring(0, caret.offset);
        expect(left.replaceAll(RegExp('[a-z]'), ''), sent, reason: 'the caret is not after it: $reason');
      }
      if (editor.undoManager.undoStack.isNonEmpty) {
        editor.undoManager.undo();
        expect(jsonEncode(editor.document.toJson()), before, reason: reason);
      }
      editor.dispose();
    }
  });
}
