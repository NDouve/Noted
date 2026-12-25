// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// After a deletion the caret is in a line of text: one that is there, or a new
// one where the deletion left none. What is typed next is never lost, and undo
// gives back the exact document.

import 'dart:async';
import 'dart:math';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  final divider = block('divider');
  final equation = block('math_equation', data: {'formula': 'x^2'});
  final image = block('image', data: {'url': '', 'width': 40.0, 'height': 20.0, 'align': 'left'});
  Map<String, Object?> line(String text) => block('paragraph', text: text);
  Position at(List<int> path, [int offset = 0]) => Position(path: path, offset: offset);

  String shape(Node n) =>
      (n.delta?.toPlainText() ?? n.type) + (n.children.isEmpty ? '' : '[${n.children.map(shape).join('|')}]');
  List<String> shapes(NotePage p) => p.blocks.map(shape).toList();

  // An editor stays open whatever is in it: a caret in a first line that goes.
  Future<NotePage> open(WidgetTester t, List<Object?> blocks) async {
    final p = NotePage(t);
    await p.pump([line('start'), ...blocks]);
    await p.edit();
    await p.editor.apply(p.editor.transaction..deleteNode(p.blocks.first));
    p.editor.undoManager.undoStack.clear();
    await p.frames();
    return p;
  }

  Future<void> select(NotePage p, Position start, Position end) async {
    unawaited(
      p.editor.updateSelectionWithReason(
        Selection(start: start, end: end),
        reason: SelectionUpdateReason.uiEvent,
      ),
    );
    await p.frames();
  }

  Future<void> undoTo(NotePage p, String was, {String? reason}) async {
    for (var i = 0; i < 6 && p.editor.document.toJson().toString() != was; i++) {
      await p.key(LogicalKeyboardKey.keyZ, ctrl: true);
    }
    expect(p.editor.document.toJson().toString(), was, reason: 'undo $reason');
  }

  Map<String, Object?> table() => tableBlock([
    ['Tap', 'Sink'],
    ['Tile', 'Door'],
  ]);
  // Its first cell holds an equation in place of text.
  Map<String, Object?> formulaTable() {
    final t = table();
    ((t['children']! as List).first as Map)['children'] = [equation];
    return t;
  }

  Map<String, Object?> list(String text, [List<Object?>? children]) =>
      block('bulleted_list', text: text, children: children);
  final cases = <String, (List<Object?>, Position, Position, List<String> deleted, Position caret)>{
    'from a divider into a table cell': (
      [
        divider,
        tableBlock([
          ['Tap', 'Sink'],
          ['Tile', 'Door'],
        ]),
        line('after'),
      ],
      at([0]),
      at([1, 1, 0], 2),
      ['table[table/cell[]|table/cell[le]|table/cell[Sink]|table/cell[Door]]', 'after'],
      at([0, 0, 0]),
    ),
    'from a divider in a list item into the next line': (
      [
        block('bulleted_list', text: 'item', children: [divider]),
        line('hello world'),
      ],
      at([0, 0]),
      at([1], 6),
      ['item', 'world'],
      at([1]),
    ),
    'over two dividers at the end': ([line('text'), divider, divider], at([1]), at([2], 1), ['text', ''], at([1])),
    'over a note of dividers': ([divider, divider], at([0]), at([1], 1), [''], at([0])),
    'over dividers before an image': ([divider, divider, image], at([0]), at([1], 1), ['', 'image'], at([0])),
    'over a divider before a line': ([divider, divider, line('after')], at([0]), at([1], 1), ['after'], at([0])),
    'over the one divider of a list item': (
      [
        block('bulleted_list', text: 'item', children: [divider]),
        image,
      ],
      at([0, 0]),
      at([0, 0], 1),
      ['item[]', 'image'],
      at([0, 0]),
    ),
    'over a part of two lines of a list': (
      [
        list('a1a'),
        list('b1b', [list('c')]),
      ],
      at([0], 1),
      at([1], 2),
      ['ab[c]'],
      at([0], 1),
    ),
    'into a nested line: the ones after it stay': (
      [
        list('a1a', [list('old')]),
        list('b', [
          list('c1c', [list('d')]),
          list('e', [list('f'), divider]),
        ]),
        list('g'),
      ],
      at([0], 1),
      at([1, 0], 2),
      ['ac[d|e[f|divider]]', 'g'],
      at([0], 1),
    ),
    'into a line two levels down': (
      [
        list('a1a'),
        list('b', [
          list('c', [list('d1d'), list('e')]),
          list('f'),
        ]),
      ],
      at([0], 1),
      at([1, 0, 0], 2),
      ['ad[e|f]'],
      at([0], 1),
    ),
    'from a line into its own nested one': (
      [
        list('a1a', [
          list('b', [list('c1c'), list('d')]),
          list('e'),
        ]),
      ],
      at([0], 1),
      at([0, 0, 0], 2),
      ['ac[d|e]'],
      at([0], 1),
    ),
    'from a heading into a nested line': (
      [
        block('heading', text: 'a1a', data: {'level': 1}),
        list('b', [list('c1c'), list('d')]),
        list('e'),
      ],
      at([0], 1),
      at([1, 0], 2),
      ['ac', 'd', 'e'],
      at([0], 1),
    ),
    'from a line to a nested divider': (
      [
        list('a1a'),
        list('b', [divider, list('c')]),
      ],
      at([0], 1),
      at([1, 0], 1),
      ['a[c]'],
      at([0], 1),
    ),
    'from a table cell to a divider': (
      [table(), divider],
      at([0, 3, 0], 2),
      at([1], 1),
      ['table[table/cell[Tap]|table/cell[Tile]|table/cell[Sink]|table/cell[Do]]'],
      at([0, 3, 0], 2),
    ),
    'from a line into a table cell': (
      [line('hello'), table()],
      at([0], 1),
      at([1, 1, 0], 2),
      ['h', 'table[table/cell[]|table/cell[le]|table/cell[Sink]|table/cell[Door]]'],
      at([0], 1),
    ),
    'over an equation in a cell': (
      [formulaTable()],
      at([0, 0, 0]),
      at([0, 0, 0], 1),
      ['table[table/cell[]|table/cell[Tile]|table/cell[Sink]|table/cell[Door]]'],
      at([0, 0, 0]),
    ),
    'from an equation in a cell into the next one': (
      [formulaTable()],
      at([0, 0, 0]),
      at([0, 1, 0], 2),
      ['table[table/cell[]|table/cell[le]|table/cell[Sink]|table/cell[Door]]'],
      at([0, 0, 0]),
    ),
    'from a line to a divider': (
      [line('hello'), divider, line('after')],
      at([0], 1),
      at([1], 1),
      ['h', 'after'],
      at([0], 1),
    ),
  };
  cases.forEach((what, c) {
    final (blocks, start, end, deleted, caret) = c;
    testWidgets('Delete $what: the caret is in a line, and typing goes there', (t) async {
      final p = await open(t, blocks);
      final was = p.editor.document.toJson().toString();
      await select(p, start, end);
      await p.key(LogicalKeyboardKey.delete);
      expect(t.takeException(), isNull);
      expect(shapes(p), deleted);
      expect(p.editor.selection, Selection.collapsed(caret));
      // One step: a line that was added goes with it.
      await p.key(LogicalKeyboardKey.keyZ, ctrl: true);
      expect(p.editor.document.toJson().toString(), was);
      await p.key(LogicalKeyboardKey.keyY, ctrl: true);
      expect(shapes(p), deleted);
      p.editor.selection = Selection.collapsed(caret);
      await p.frames();
      await LateEngine(t).type('Z');
      await p.frames();
      expect(p.editor.getNodeAtPath(caret.path)!.delta!.toPlainText()[caret.offset], 'Z');
      await undoTo(p, was);
    }, variant: onWindows);
  });

  for (final (what, run) in [
    ('Enter', (EditorState e) => insertNewLine.execute(e)),
    ('/', (EditorState e) => slashCommand.execute(e)),
  ]) {
    testWidgets('$what over a divider and a part of a line goes in the line that is left', (t) async {
      final p = await open(t, [
        block('bulleted_list', text: 'item', children: [divider]),
        line('hello world'),
      ]);
      await select(p, at([0, 0], 1), at([1], 6));
      await run(p.editor);
      await p.frames();
      expect(shapes(p), what == '/' ? ['item', '/world'] : ['item', '', 'world']);
      expect(t.takeException(), isNull);
      if (what == '/') await p.key(LogicalKeyboardKey.escape);
    }, variant: onWindows);
  }

  const runs = int.fromEnvironment('DELETE_RUNS', defaultValue: 60);
  const from = int.fromEnvironment('DELETE_SEED', defaultValue: 0);
  testWidgets(
    'random selections deleted, typed over or pasted over: what is typed next is kept',
    (t) async {
      for (var seed = from; seed < from + runs; seed++) {
        final r = Random(seed);
        var words = 0;
        String word() => 'w${words++}q';
        Map<String, Object?> any(int depth) {
          final children = depth < 2 && r.nextInt(3) == 0
              ? [for (var i = 0; i <= r.nextInt(2); i++) any(depth + 1)]
              : null;
          return switch (r.nextInt(depth == 0 ? 8 : 6)) {
            0 || 1 => block('paragraph', text: word(), children: children),
            2 => block('bulleted_list', text: word(), children: children),
            3 => divider,
            4 => image,
            5 => equation,
            6 => block('todo_list', text: word(), data: {'checked': false}, children: children),
            _ => tableBlock([
              for (var i = 0; i <= r.nextInt(2); i++) [word(), word()],
            ]),
          };
        }

        final blocks = [for (var i = 0; i < 1 + r.nextInt(5); i++) any(0)];
        final p = await open(t, blocks);
        final e = p.editor;
        final all = <Node>[];
        void walk(Node n) {
          if (n.type != 'table/cell' && n.parent != null) all.add(n);
          n.children.forEach(walk);
        }

        walk(e.document.root);
        Position place() {
          final n = all[r.nextInt(all.length)];
          return Position(path: n.path, offset: r.nextInt((n.delta?.length ?? 1) + 1));
        }

        final selection = Selection(start: place(), end: place());
        if (selection.isCollapsed) {
          await t.pumpWidget(const Tooltip(message: ''));
          await p.frames(1);
          continue;
        }
        final way = ['delete', 'type', 'paste', 'paste lines'][r.nextInt(4)];
        final reason = 'seed $seed: $way ${shapes(p)} $selection';
        final was = e.document.toJson().toString();
        await select(p, selection.start, selection.end);
        // What isn't selected stays: before the start and after the end.
        final s = selection.normalized;
        final before = e.getNodeAtPath(s.start.path)!.delta?.toPlainText().substring(0, s.start.offset) ?? '';
        final after = e.getNodeAtPath(s.end.path)!.delta?.toPlainText().substring(s.end.offset) ?? '';
        final later = [
          for (final n in all)
            // (The cells go with a table the selection ends at.)
            if (n.path > s.end.path &&
                n.delta != null &&
                n.findParent((e) => e.type == 'table' && e.path.equals(s.end.path)) == null)
              (n.delta!.toPlainText(), shape(n)),
        ];
        final others = {
          for (final type in ['divider', 'image', 'math_equation'])
            type: all.where((n) => n.type == type && (n.path < s.start.path || n.path > s.end.path)).length,
        };
        final gone = [
          for (final n in all)
            if (n.path > s.start.path && n.path < s.end.path && n.delta != null) n.delta!.toPlainText(),
        ];
        final engine = LateEngine(t);
        switch (way) {
          case 'delete':
            await p.key(LogicalKeyboardKey.delete);
          case 'type':
            await engine.type('Y');
          case 'paste':
            await p.paste('PASTE');
          case _:
            await p.paste('PASTE\nLINE');
        }
        await p.frames();
        expect(t.takeException(), isNull, reason: reason);
        if (way == 'delete') {
          final caret = e.selection!;
          expect(caret.isCollapsed, isTrue, reason: reason);
          final text = e.getNodeAtPath(caret.end.path)?.delta;
          expect(text, isNotNull, reason: '$reason -> ${shapes(p)} $caret');
          expect(caret.end.offset, lessThanOrEqualTo(text!.length), reason: reason);
        }
        engine.read();
        await engine.type('Z');
        await p.frames();
        expect(t.takeException(), isNull, reason: reason);
        final now = shapes(p).join('\n');
        expect('Z'.allMatches(now).length, 1, reason: '$reason -> $now');
        final caret = e.selection!.end;
        final text = e.getNodeAtPath(caret.path)!.delta!.toPlainText();
        expect(caret.offset > 0 && text[caret.offset - 1] == 'Z', isTrue, reason: '$reason -> $now, caret $caret');
        if (way == 'type') expect(now, contains('YZ'), reason: '$reason -> $now');
        if (way.startsWith('paste')) {
          expect(now, contains(way == 'paste' ? 'PASTEZ' : 'LINEZ'), reason: '$reason -> $now');
        }
        expect(now, contains(before), reason: '$reason -> $now');
        expect(now, contains(after), reason: '$reason -> $now');
        // In their order, with their own nesting.
        var from = -1;
        for (final (text, whole) in later) {
          expect(now, contains(whole), reason: '$reason -> $now');
          expect(now.indexOf(text), greaterThan(from), reason: '$reason -> $now');
          from = now.indexOf(text);
        }
        for (final MapEntry(key: type, value: count) in others.entries) {
          expect(
            type.allMatches(now).length,
            way == 'delete' ? count : greaterThanOrEqualTo(count),
            reason: '$reason -> $now',
          );
        }
        for (final text in gone) {
          expect(now, isNot(contains(text)), reason: '$reason -> $now');
        }
        await undoTo(p, was, reason: reason);
        await t.pumpWidget(const Tooltip(message: ''));
        await p.frames();
      }
    },
    variant: onWindows,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
