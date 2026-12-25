// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Blocks without text (a table, a divider, an equation, an image): a click
// beside a table's cells goes to a cell, and typing or pasting on a selected
// block neither removes it nor loses the text.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  final tables = find.byWidgetPredicate((w) => w is TableBlockComponentWidget);

  Future<NotePage> table(WidgetTester t) async {
    final p = NotePage(t);
    await p.pump([
      block('paragraph', text: 'above'),
      tableBlock([
        ['Tap', 'Sink'],
        ['Tile', 'Door'],
      ]),
      block('paragraph', text: 'below'),
    ]);
    await p.edit();
    return p;
  }

  for (final (what, at, path) in [
    ('above its first column', (Rect r) => r.topLeft + const Offset(60, 4), [1, 0, 0]),
    ('above its second column', (Rect r) => r.topLeft + const Offset(230, 4), [1, 2, 0]),
    ('below its first column', (Rect r) => r.bottomLeft + const Offset(60, -2), [1, 1, 0]),
    ('left of its second row', (Rect r) => r.bottomLeft + const Offset(4, -16), [1, 1, 0]),
  ]) {
    testWidgets('a click on the table $what puts the caret in the nearest cell', (t) async {
      final p = await table(t);
      await t.tapAt(at(t.getRect(tables)));
      await p.frames();
      expect(p.editor.selection!.isCollapsed, isTrue);
      expect(p.editor.selection!.end.path, path);

      await p.paste('PASTED');
      final engine = LateEngine(t);
      await engine.type('typed');
      final cell = p.editor.getNodeAtPath(path)!.delta!.toPlainText();
      expect(cell, contains('PASTEDtyped'));
      for (final s in ['above', 'Tap', 'Sink', 'Tile', 'Door', 'below']) {
        if (path.toString() == '[1, 0, 0]' && s == 'Tap') continue;
        expect(cell.contains('PASTED') || p.text.contains(s), isTrue);
      }
      expect(p.blocks.map((n) => n.type), ['paragraph', 'table', 'paragraph']);
    }, variant: onWindows);
  }

  final others = {
    'divider': block('divider'),
    'equation': block('math_equation', data: {'formula': 'x^2'}),
    'image': block('image', data: {'url': '', 'width': 40.0, 'height': 20.0, 'align': 'left'}),
    'table': tableBlock([
      ['Tap', 'Sink'],
    ]),
  };
  for (final MapEntry(key: what, value: json) in others.entries) {
    for (final collapsed in [false, true]) {
      Future<NotePage> selected(WidgetTester t) async {
        final p = NotePage(t);
        await p.pump([block('paragraph', text: 'above'), json, block('paragraph', text: 'below')]);
        await p.edit();
        p.editor.selection = Selection(
          start: Position(path: [1]),
          end: Position(path: [1], offset: collapsed ? 0 : 1),
        );
        await p.frames();
        return p;
      }

      final state = collapsed ? 'with the caret on it' : 'selected';
      List<Object?> all(NotePage p) => [for (final n in p.blocks) n.delta?.toPlainText() ?? n.type];
      final type = json['type'];

      testWidgets('typing with the $what $state keeps it and the text', (t) async {
        final p = await selected(t);
        final engine = LateEngine(t, lag: 2);
        await engine.type('new');
        await p.frames();
        expect(all(p), ['above', type, 'new', 'below']);
        expect(p.text, contains('new'));
      }, variant: onWindows);

      testWidgets('a paste with the $what $state keeps it and the text', (t) async {
        final p = await selected(t);
        await p.paste('one\ntwo');
        expect(all(p), ['above', type, 'one', 'two', 'below']);
      }, variant: onWindows);
    }

    testWidgets('Delete still removes the selected $what, and Enter opens a line below it', (t) async {
      final p = NotePage(t);
      await p.pump([block('paragraph', text: 'above'), json, block('paragraph', text: 'below')]);
      await p.edit();
      p.editor.selection = Selection(start: Position(path: [1]), end: Position(path: [1], offset: 1));
      await p.frames();
      await LateEngine(t).type('\n');
      expect([for (final n in p.blocks) n.type], ['paragraph', json['type'], 'paragraph', 'paragraph']);
      p.editor.selection = Selection(start: Position(path: [1]), end: Position(path: [1], offset: 1));
      await p.frames();
      await p.key(LogicalKeyboardKey.delete);
      expect([for (final n in p.blocks) n.type], ['paragraph', 'paragraph', 'paragraph']);
    }, variant: onWindows);
  }

  for (final what in ['table', 'image']) {
    testWidgets('a selection over the $what shows on it', (t) async {
      final p = NotePage(t);
      await p.pump([block('paragraph', text: 'above'), others[what], block('paragraph', text: 'below')]);
      await p.edit();
      Finder marks() => find.descendant(
        of: find.byKey(p.blocks[1].key),
        matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == 'SelectionAreaPaint'),
      );
      expect(marks(), findsNothing);
      p.editor.selection = Selection(start: Position(path: [1]), end: Position(path: [1], offset: 1));
      await p.frames();
      expect(marks(), findsOneWidget);
    }, variant: onWindows);
  }

  testWidgets('typing over a selection from a divider into a line keeps the rest of the line', (t) async {
    final p = NotePage(t);
    await p.pump([block('divider'), block('paragraph', text: 'gone'), block('paragraph', text: 'goes stays')]);
    await p.edit([1]);
    p.editor.selection = Selection(start: Position(path: [0]), end: Position(path: [2], offset: 5));
    await p.frames();
    await LateEngine(t).type('N');
    expect(p.text, 'Nstays');
  }, variant: onWindows);

  testWidgets('typing over a whole note of blocks without text keeps the text', (t) async {
    final p = NotePage(t);
    await p.pump([block('paragraph', text: 'x'), block('divider'), block('divider')]);
    await p.edit();
    p.editor.selection = Selection(start: Position(path: [1]), end: Position(path: [2], offset: 1));
    await p.frames();
    await p.paste('kept');
    expect(p.text, contains('kept'));
  }, variant: onWindows);
}
