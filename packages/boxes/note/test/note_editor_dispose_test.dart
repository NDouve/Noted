// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Backstop for an encrypted box (invariant 3): a disposed note editor keeps
// neither its undo and redo history nor its document's content, whatever still
// points to it by mistake.

import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/src/note_editor_state.dart';

void main() {
  NoteEditorState make() => NoteEditorState(
    document: Document.fromJson({
      'document': {
        'type': 'page',
        'children': [
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': 'SECRET words'},
              ],
            },
          },
        ],
      },
    }),
  );

  test('dispose clears the undo and redo history and the document\'s content', () async {
    final editor = make();
    final node = editor.document.root.children.single;
    await editor.apply(editor.transaction..insertText(node, 0, 'TYPED '));
    await editor.apply(editor.transaction..insertText(node, 0, 'MORE '));
    editor.undoManager.undo();
    expect(editor.undoManager.undoStack.isNonEmpty || editor.undoManager.redoStack.isNonEmpty, isTrue);
    expect(editor.document.root.children, isNotEmpty);

    editor.dispose();

    expect(editor.undoManager.undoStack.isEmpty, isTrue);
    expect(editor.undoManager.redoStack.isEmpty, isTrue);
    expect(editor.document.root.children, isEmpty);
    expect(node.delta, isNull);
    expect(node.attributes, isEmpty);
    expect(node.parent, isNull);
  });

  // The history is emptied once, by the base class's dispose (the vendored
  // appflowy_editor patch). The state's stacks cannot be swapped for counting
  // ones (`undoManager` is late final), so the override is checked by source.
  test('the note editor state leaves the history to the base class dispose', () {
    final source = File('lib/src/note_editor_state.dart').readAsStringSync();
    expect(source, isNot(contains('undoStack.clear')));
    expect(source, isNot(contains('redoStack.clear')));
  });

  test('before dispose the document and its history are whole', () async {
    final editor = make();
    final node = editor.document.root.children.single;
    await editor.apply(editor.transaction..insertText(node, 0, 'TYPED '));
    expect(node.delta!.toPlainText(), 'TYPED SECRET words');
    expect(editor.undoManager.undoStack.isNonEmpty, isTrue);
    editor.dispose();
  });
}
