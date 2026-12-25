// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Copy and paste of formatted text: inside Noted.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';

import 'note_editor_support.dart';

void main() {
  /// The system clipboard: only its text.
  String? clipboard;
  void useClipboard(WidgetTester t, [String? text]) {
    clipboard = text;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
      if (call.method == 'Clipboard.getData') return clipboard == null ? null : {'text': clipboard};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  Future<void> copy(NotePage p, Selection s) async {
    p.editor.selection = s;
    await p.key(LogicalKeyboardKey.keyC, ctrl: true);
  }

  Future<void> paste(NotePage p) => p.key(LogicalKeyboardKey.keyV, ctrl: true);
  Future<void> undo(NotePage p) => p.key(LogicalKeyboardKey.keyZ, ctrl: true);

  Position at(List<int> path, int offset) => Position(path: path, offset: offset);

  /// The note, a line per block: its type, its text, its marks.
  List<String> shape(List<Node> nodes, [String indent = '']) => [
    for (final n in nodes)
      if (n.type == 'table')
        '${indent}table ${[
          for (final c in n.children) [for (final b in c.children) b.delta?.toPlainText() ?? b.type].join('/'),
        ]}'
      else ...[
        '$indent${n.type}${n.attributes['level'] ?? ''}${n.attributes['checked'] == true ? ' done' : ''}: ${[for (final op in n.delta ?? Delta()) '${(op as TextInsert).text}${op.attributes == null ? '' : '{${op.attributes!.entries.map((e) => e.value == true ? e.key : e.value).join(',')}}'}'].join()}',
        ...shape(n.children, '$indent  '),
      ],
  ];

  List<Object?> everything() => [
    block('heading', text: 'Plan', data: {'level': 2}),
    block(
      'paragraph',
      data: {
        'delta': [
          {'insert': 'a '},
          {
            'insert': 'bold',
            'attributes': {'bold': true},
          },
          {'insert': ' '},
          {
            'insert': 'link',
            'attributes': {'href': 'https://example.com/'},
          },
        ],
      },
    ),
    block(
      'bulleted_list',
      text: 'one',
      children: [block('numbered_list', text: 'inner')],
    ),
    block('todo_list', text: 'done', data: {'checked': true}),
    tableBlock([
      ['Item', 'Price'],
      ['Tiles', '120'],
    ]),
    block('quote', text: 'last'),
    block('paragraph', text: ''),
  ];

  final everythingShape = [
    'heading2: Plan',
    'paragraph: a bold{bold} link{https://example.com/}',
    'bulleted_list: one',
    '  numbered_list: inner',
    'todo_list done: done',
    'table [Item, Tiles, Price, 120]',
    'quote: last',
  ];

  group('inside Noted', () {
    testWidgets('a copy keeps headings, lists, ticks, marks, links and tables, one Undo takes it back', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([5], 4)));
      expect(clipboard, 'Plan\na bold link\none\ninner\ndone\nItem\tPrice\nTiles\t120\nlast');
      await p.caret([6], 0);
      final before = shape(p.blocks);
      await paste(p);
      expect(shape(p.blocks), [...everythingShape, ...everythingShape]);
      expect(p.editor.selection, Selection.collapsed(at([11], 4)));
      expect(p.text, contains('Tiles | 120'));
      await undo(p);
      expect(shape(p.blocks), before);
    }, variant: onWindows);

    testWidgets('only the selected text of the first and last block is copied', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 2), end: at([1], 4)));
      expect(clipboard, 'an\na bo');
      await p.caret([6], 0);
      await paste(p);
      expect(shape(p.blocks.sublist(6)), ['heading2: an', 'paragraph: a bo{bold}']);
    }, variant: onWindows);

    testWidgets('a cut goes and comes back with its formatting', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      p.editor.selection = Selection(start: at([1], 0), end: at([1], 11));
      await p.key(LogicalKeyboardKey.keyX, ctrl: true);
      expect(p.blocks[1].delta, isEmpty);
      await p.caret([6], 0);
      await paste(p);
      expect(shape([p.blocks[6]]), ['paragraph: a bold{bold} link{https://example.com/}']);
    }, variant: onWindows);

    testWidgets('a selected table is copied, and other text on the clipboard ends it', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection.single(path: [4], startOffset: 0, endOffset: 1));
      expect(clipboard, 'Item\tPrice\nTiles\t120');
      expect(NoteClipboard.debugCopied, isNotNull);
      clipboard = 'elsewhere';
      await p.caret([6], 0);
      await paste(p);
      expect(shape([p.blocks[6]]), ['paragraph: elsewhere']);
      expect(NoteClipboard.debugCopied, isNull, reason: 'no longer kept');
    }, variant: onWindows);

    testWidgets('a mark of another box type stays behind', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'one', data: {'aiMark': 'x'}),
        block('paragraph', text: 'two'),
      ]);
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 3)));
      expect(NoteClipboard.debugCopied!.blocks, isNot(contains('aiMark')));
    }, variant: onWindows);

    testWidgets('an equation is copied with its formula', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'one'),
        block('math_equation', data: {'formula': 'x^2'}),
        block('paragraph', text: ''),
      ]);
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 1)));
      expect(clipboard, 'one\n\$\$x^2\$\$');
      await p.caret([2], 0);
      await paste(p);
      expect(p.blocks[3].attributes['formula'], 'x^2');
    }, variant: onWindows);

    testWidgets('Ctrl+Shift+V pastes the text alone', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 11)));
      await p.caret([6], 0);
      final before = shape(p.blocks);
      await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
      expect(shape(p.blocks.sublist(6)), ['paragraph: Plan', 'paragraph: a bold link']);
      await undo(p);
      expect(shape(p.blocks), before);
    }, variant: onWindows);
  });
}
