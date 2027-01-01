// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Lines pasted into a table cell all show, and so do the blocks of a cell
// that got several of them earlier.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

import 'note_editor_support.dart';

void main() {
  /// The part of the screen each of [words] is drawn in, and the cell
  /// [path] is within its row.
  void expectShownIn(NotePage p, List<int> path, List<String> words) {
    final cell = p.editor.getNodeAtPath(path)!;
    final area = (cell.renderBox!.localToGlobal(Offset.zero) & cell.renderBox!.size).inflate(1);
    for (final word in words) {
      final found = [
        for (final r in p.t.renderObjectList<RenderParagraph>(find.byType(RichText)))
          if (r.text.toPlainText().contains(word)) r,
      ];
      expect(found, isNotEmpty, reason: '$word is not drawn');
      final r = found.first;
      final at = r.text.toPlainText().indexOf(word);
      final box = r.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + word.length)).first;
      final rect = r.localToGlobal(Offset(box.left, box.top)) & Size(box.right - box.left, box.bottom - box.top);
      expect(area.contains(rect.topLeft) && area.contains(rect.bottomRight), isTrue, reason: '$word at $rect, cell $area');
    }
    // The next row starts below it, and the table's stored height holds both.
    final next = p.editor.getNodeAtPath([path.first, path.last + 1])!;
    expect(next.renderBox!.localToGlobal(Offset.zero).dy, greaterThanOrEqualTo(area.bottom - 2));
    expect(cell.attributes['height'], cell.renderBox!.size.height);
  }

  testWidgets('lines pasted into a cell all show, and the row grows', (t) async {
    final p = NotePage(t);
    await p.pump([
      block('paragraph', text: 'above'),
      tableBlock([
        ['Tap', 'Sink'],
        ['Tile', 'Door'],
      ]),
    ]);
    await p.edit([1, 0, 0], 3);
    final before = p.blocks[1].renderBox!.size.height;
    await p.paste('alpha\r\nbravo\r\ncharlie');
    expect(p.editor.getNodeAtPath([1, 0])!.children, hasLength(1));
    expectShownIn(p, [1, 0], ['Tapalpha', 'bravo', 'charlie']);
    expect(p.blocks[1].renderBox!.size.height, greaterThan(before + 30));

    // What is typed next goes after the pasted text.
    await LateEngine(t).type('!');
    expect(p.editor.getNodeAtPath([1, 0, 0])!.delta!.toPlainText(), 'Tapalpha\nbravo\ncharlie!');
    expect(p.editor.getNodeAtPath([1, 2, 0])!.delta!.toPlainText(), 'Sink');
  }, variant: onWindows);

  testWidgets('lines pasted over a selection in a cell replace it', (t) async {
    final p = NotePage(t);
    await p.pump([
      tableBlock([
        ['one two three', 'Sink'],
      ]),
    ]);
    await p.edit([0, 0, 0]);
    p.editor.selection = Selection.single(path: [0, 0, 0], startOffset: 4, endOffset: 7);
    await p.frames();
    await p.paste('a\nb');
    expect(p.editor.getNodeAtPath([0, 0, 0])!.delta!.toPlainText(), 'one a\nb three');
    expect(p.editor.selection, Selection.collapsed(Position(path: [0, 0, 0], offset: 7)));
  }, variant: onWindows);

  testWidgets('a cell that already holds several lines shows them all, open and idle', (t) async {
    final table = tableBlock([
      ['Tap', 'Sink'],
      ['Tile', 'Door'],
    ]);
    final cell = (table['children']! as List).first as Map;
    (cell['children'] as List).addAll([block('paragraph', text: 'bravo'), block('paragraph', text: 'charlie')]);
    final p = NotePage(t);
    await p.pump([table, block('paragraph', text: 'below')]);
    expect(find.byType(AppFlowyEditor), findsNothing);
    final idle = t.getRect(find.byKey(const ValueKey('note-cell-0-0')));
    for (final s in ['bravo', 'charlie']) {
      final at = t.getRect(find.textContaining(s, findRichText: true).first);
      expect(idle.contains(at.topLeft) && idle.contains(at.bottomLeft), isTrue, reason: '$s at $at, cell $idle');
    }

    await p.edit([1]);
    expectShownIn(p, [0, 0], ['Tap', 'bravo', 'charlie']);

    // A click on a line puts the caret there.
    final second = p.editor.getNodeAtPath([0, 0, 1])!.renderBox!;
    await t.tapAt(second.localToGlobal(second.size.center(Offset.zero)));
    await p.frames();
    expect(p.editor.selection!.end.path, [0, 0, 1]);
    await LateEngine(t).type('!');
    await p.frames();
    expect(t.takeException(), isNull);
  }, variant: onWindows);

  group('a cell with several lines keeps its row tall enough', () {
    Map<String, Object?> tableOf(List<String> lines) {
      final table = tableBlock([
        ['Tap', 'Sink'],
        ['Tile', 'Door'],
      ]);
      final cell = (table['children']! as List).first as Map;
      cell['children'] = [for (final l in lines) block('paragraph', text: l)];
      return table;
    }

    Future<NotePage> open(WidgetTester t) async {
      final p = NotePage(t);
      await p.pump([
        tableOf(['Tap', 'bravo', 'charlie']),
        block('paragraph', text: 'below'),
      ]);
      await p.edit([1]);
      return p;
    }

    double row(NotePage p) => p.editor.getNodeAtPath([0, 0])!.attributes['height']! as double;

    testWidgets('over a paste and its undo', (t) async {
      final p = await open(t);
      final before = row(p);
      await p.caret([0, 0, 1], 5);
      await p.paste('one\ntwo');
      expectShownIn(p, [0, 0], ['Tap', 'bravoone', 'charlie']);
      expect(row(p), greaterThan(before + 10));
      await p.key(LogicalKeyboardKey.keyZ, ctrl: true);
      expectShownIn(p, [0, 0], ['Tap', 'bravo', 'charlie']);
      expect(row(p), before);
    }, variant: onWindows);

    testWidgets('over a line that comes later, and what is typed in it', (t) async {
      final p = await open(t);
      final before = row(p);
      final e = p.editor;
      await e.apply(e.transaction..insertNode([0, 0, 3], paragraphNode(text: 'delta')));
      await p.frames();
      expectShownIn(p, [0, 0], ['Tap', 'bravo', 'charlie', 'delta']);
      final four = row(p);
      expect(four, greaterThan(before + 10));
      await e.apply(e.transaction..insertText(e.getNodeAtPath([0, 0, 3])!, 5, ' and a text that is far too long for one line'));
      await p.frames();
      expect(row(p), greaterThan(four + 10));
      expectShownIn(p, [0, 0], ['Tap', 'bravo', 'charlie', 'delta']);
    }, variant: onWindows);

    testWidgets('over a change from another device', (t) async {
      final p = await open(t);
      const codec = NoteCodec();
      final theirs = codec.decode({
        'document': {
          'type': 'page',
          'children': [
            tableOf(['Tap', 'bravo', 'new', 'charlie']),
            block('paragraph', text: 'below'),
          ],
        },
      }, 1);
      final box = p.c.page.node('n')! as BoxRecord;
      final before = row(p);
      p.c.applyExternal(p.c.page.replaceNode(commitBox(box, codec, theirs, device: 'other')));
      await p.frames(10);
      expectShownIn(p, [0, 0], ['Tap', 'bravo', 'new', 'charlie']);
      expect(row(p), greaterThan(before + 10));
      expect(t.takeException(), isNull);
    }, variant: onWindows);
  });
}
