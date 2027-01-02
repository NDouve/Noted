// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The draft over a cell: what writes it, what drops it, and that it is never
// lost nor written over a cell it wasn't typed over.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_tabs.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

final SheetData start = box([
  ['a', 'b', 'c'],
  ['d', 'e', 'f'],
  ['g', 'h', 'i'],
]);

SheetData edited(SheetData data, SheetOutcome Function(SheetCommands c) change) =>
    changed(change(SheetCommands(data))).data;

void main() {
  Future<SheetWorld> typing(WidgetTester t, {SheetData? data, String text = 'typed', String cell = 'B2'}) async {
    final w = SheetWorld(t, data ?? start);
    await w.pump();
    await w.click(cell);
    await w.type(text);
    expect(w.state.draft, isNotNull);
    return w;
  }

  group('ends', () {
    testWidgets('with Enter, Tab and an arrow, which move on, as one step', (t) async {
      final w = await typing(t);
      expect(w.cell('B2'), 'e', reason: 'nothing is written while typing');
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('B2'), w.selected), ('typed', 'B3'));
      await w.type('two');
      await w.key(LogicalKeyboardKey.tab);
      expect((w.cell('B3'), w.selected), ('two', 'C3'));
      await w.type('three');
      await w.key(LogicalKeyboardKey.arrowUp);
      expect((w.cell('C3'), w.selected), ('three', 'C2'));
      w.c.undo();
      await t.pump();
      expect((w.cell('C3'), w.cell('B3')), ('i', 'two'));
    });

    testWidgets('with an arrow only after typing: F2 and a double click keep it for the caret', (t) async {
      final w = await typing(t);
      await w.key(LogicalKeyboardKey.enter);
      await w.key(LogicalKeyboardKey.f2);
      expect(w.draftText, 'h');
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect(w.state.draft, isNotNull);
      expect(w.selected, 'B3');
    });

    testWidgets('with Escape, which writes nothing', (t) async {
      final w = await typing(t);
      await w.key(LogicalKeyboardKey.escape);
      expect(w.state.draft, isNull);
      expect((w.cell('B2'), w.c.canUndo), ('e', false));
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.selected, 'B3', reason: 'the grid has the keyboard');
    });

    testWidgets('with a click on another cell, and with the loss of the keyboard', (t) async {
      final w = await typing(t);
      await w.click('A1');
      expect((w.cell('B2'), w.selected), ('typed', 'A1'));
      await w.type('first');
      await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.cell('A1'), 'first');
      expect(find.byKey(sheetFormulaFieldKey), findsNothing);
    });

    testWidgets('with the page: a box taken away writes it', (t) async {
      final w = await typing(t);
      await t.pumpWidget(const SizedBox());
      expect(w.cell('B2'), 'typed');
    });

    testWidgets('with commitOpenEditors (a page switch, an exit)', (t) async {
      final w = await typing(t);
      w.c.commitOpenEditors();
      expect(w.cell('B2'), 'typed');
      expect(w.c.hasOpenEditorCommits, isFalse);
      await t.pump();
      expect(w.state.draft, isNull);
    });

    testWidgets('a text typed in a new, still empty box is there after the keyboard goes', (t) async {
      final w = SheetWorld(t, const SheetCodec().create());
      await w.pump();
      await w.click('A1');
      await w.type('kept');
      await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.cell('A1'), 'kept');
    });
  });

  testWidgets('the formula bar and the cell share it; Alt+Enter breaks the line', (t) async {
    final w = await typing(t);
    final bar = find.byKey(sheetFormulaFieldKey);
    expect(t.widget<TextField>(bar).controller!.text, 'typed');
    await w.key(LogicalKeyboardKey.enter, alt: true);
    expect(w.draftText, 'typed\n');
    await w.key(LogicalKeyboardKey.escape);
    await t.tap(bar, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.enterText(bar, '=1+2');
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('B2'), w.shown('B2')), ('=1+2', '3'));
  });

  testWidgets('a formula that can\'t be read is kept and shows its error', (t) async {
    final w = await typing(t, text: '=1+');
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('B2'), w.shown('B2')), ('=1+', '#ERROR!'));
  });

  group('and an outside change', () {
    testWidgets('to another cell of the sheet: the grid shows it, the draft stays on its cell', (t) async {
      final w = await typing(t);
      w.outside(edited(start, (c) => c.commitText(at(start, 'A3'), 'theirs')));
      await t.pump();
      expect((w.shown('A3'), w.draftText), ('theirs', 'typed'));
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('A3'), w.cell('B2')), ('theirs', 'typed'));
    });

    testWidgets('that moves its row: the draft follows it', (t) async {
      final w = await typing(t);
      w.outside(edited(start, (c) => c.insertRows(0, 0, 2)));
      await t.pump();
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('B4'), w.cell('B2')), ('typed', ''));
    });

    group('that moves its row: the selection goes with it,', () {
      String address(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('sheet-cell-name'))).data!;

      for (final (key, next) in [(LogicalKeyboardKey.enter, 'B5'), (LogicalKeyboardKey.tab, 'C4')]) {
        testWidgets('and ${key.keyLabel} goes on from there', (t) async {
          final w = await typing(t);
          w.outside(edited(start, (c) => c.insertRows(0, 0, 2)));
          await t.pump();
          expect((w.selected, address(t)), ('B4', 'B4'));
          await w.key(key);
          expect((w.cell('B4'), w.selected, address(t)), ('typed', next, next));
        });
      }

      testWidgets('also when the grid hasn\'t shown it yet', (t) async {
        final w = await typing(t);
        w.outside(edited(start, (c) => c.insertRows(0, 0, 2)));
        await w.key(LogicalKeyboardKey.enter);
        expect((w.cell('B4'), w.selected), ('typed', 'B5'));
      });

      testWidgets('and so does a command', (t) async {
        final w = await typing(t);
        w.outside(edited(start, (c) => c.insertRows(0, 0, 2)));
        await t.pump();
        await w.run(SheetTool.deleteRows.id);
        expect((w.cell('A3'), w.cell('A4')), ('a', 'g'));
      });

      testWidgets('and not back to a row like it that came with the text', (t) async {
        final w = await typing(t);
        w.outside(edited(start, (c) => c.pasteText('d\te\tf', at(start, 'A6'))));
        await t.pump();
        await w.key(LogicalKeyboardKey.enter);
        expect((w.cell('B2'), w.cell('B6'), w.selected), ('typed', 'e', 'B3'));
      });
    });

    testWidgets('that takes its row: a command writes the text to "Recovered text", and leaves it there', (t) async {
      final w = await typing(t);
      w.outside(edited(start, (c) => c.deleteRows(0, 1, 1)));
      await t.pump();
      await w.run(SheetTool.deleteRows.id);
      expect(w.cell('Recovered text!A1'), 'typed');
      expect(w.saved.sheets.first.usedRows, 2);
    });

    testWidgets('that takes its row: it goes to "Recovered text", and the bar says so', (t) async {
      final w = await typing(t);
      w.outside(edited(start, (c) => c.deleteRows(0, 1, 1)));
      await t.pump();
      expect(find.text('Goes to "Recovered text"'), findsOneWidget);
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('B2'), w.cell('Recovered text!A1')), ('h', 'typed'));
      expect(w.state.sheet, 1);
    });

    testWidgets('that changes its row, which another was like: the other one stays as it is', (t) async {
      final twins = box([
        ['a'],
        ['twice'],
        ['twice'],
      ]);
      final w = await typing(t, data: twins, cell: 'A2');
      w.outside(edited(twins, (c) => c.commitText(at(twins, 'A2'), 'theirs')));
      await t.pump();
      w.c.commitOpenEditors();
      expect((w.cell('A2'), w.cell('A3')), ('theirs', 'twice'));
      expect(contentAt(w.saved, 'Recovered text!A1'), 'TextValue(typed)');
      await t.pump();
    });

    testWidgets('that takes its sheet', (t) async {
      final two = boxOf([
        sheetJson([
          ['x'],
        ]),
        sheetJson([
          ['y'],
        ], name: 'Other'),
      ]);
      final w = await typing(t, data: two, cell: 'A1');
      w.outside(edited(two, (c) => c.deleteSheet(0)));
      await t.pump();
      expect(w.draftText, 'typed');
      await w.key(LogicalKeyboardKey.enter);
      expect(w.saved.sheets.map((s) => s.name), ['Other', 'Recovered text']);
      expect(w.cell('Other!A1'), 'y');
    });

    testWidgets('that the grid hasn\'t shown yet: the write is on the page\'s data', (t) async {
      final w = await typing(t);
      w.outside(edited(start, (c) => c.commitText(at(start, 'A3'), 'theirs')));
      w.c.commitOpenEditors();
      expect((w.cell('A3'), w.cell('B2')), ('theirs', 'typed'));
      await t.pump();
      // Any other command stops, once the new data shows.
      w.outside(edited(w.saved, (c) => c.commitText(at(start, 'A3'), 'again')));
      w.state.run(SheetTool.deleteRows);
      expect(w.saved.sheets.single.usedRows, 3);
      await t.pump();
      expect(find.text(sheetChangedNotice), findsOneWidget);
      expect(w.shown('A3'), 'again');
    });
  });

  group('and a box from sync that can\'t be written:', () {
    void outside(SheetWorld w, int version, Object? data) => w.c.applyExternal(
      w.c.page.replaceNode(
        w.record.withContent(
          device: 'other',
          at: 1900000000000,
          data: RawJson.encode(data),
          dataVersion: version,
          snapshotText: 'theirs',
          newRev: newId(),
        ),
      ),
      save: false,
    );

    const newer = {'v': 99, 'cells': 'x'}, unreadable = {'v': 1, 'sheets': 'x'};
    // Their version as the page keeps it beside ours (0051): byte for byte.
    (int, RawJson?) theirs(SheetWorld w) {
      final node = readNode(w.record.conflicts.single.node!, fallbackId: w.id) as BoxRecord;
      return (node.dataVersion, node.data);
    }

    for (final key in ['encrypted', 'cipher']) {
      testWidgets('marked $key: the text goes to a new box below it', (t) async {
        final w = await typing(t, text: '=1+2');
        final marked = readNode(
          RawJson.trusted(w.record.toRaw().text.replaceFirst('"noted":{', '"noted":{"$key":true,')),
          fallbackId: w.record.id,
        );
        w.c.applyExternal(w.c.page.replaceNode(marked), save: false);
        await t.pump();
        await t.pump();
        expect(w.record.toRaw().text, marked.toRaw().text, reason: 'it stays as it came');
        final added = w.c.page.nodes.last as BoxRecord;
        expect(w.c.page.nodes, hasLength(2));
        expect(contentAt(const SheetCodec().decode(added.data!.decode(), added.dataVersion), 'A1'), 'TextValue(=1+2)');
      });
    }
    testWidgets('a newer version: the canvas takes the text first, and keeps both', (t) async {
      final w = await typing(t, text: '=1+2');
      outside(w, 99, newer);
      await t.pump();
      await t.pump();
      expect(w.c.page.nodes, hasLength(1));
      expect(contentAt(w.saved, 'B2'), '=1+2');
      expect(theirs(w), (99, RawJson.encode(newer)));
    });

    testWidgets('unreadable: the text goes to a new box below it', (t) async {
      final w = await typing(t, text: '=1+2');
      outside(w, 1, unreadable);
      await t.pump();
      await t.pump();
      expect((w.record.dataVersion, w.record.data), (1, RawJson.encode(unreadable)), reason: 'it stays as it came');
      final added = w.c.page.nodes.last as BoxRecord;
      expect(w.c.page.nodes, hasLength(2));
      expect(added.bounds.y, greaterThan(w.record.bounds.bottom));
      final kept = const SheetCodec().decode(added.data!.decode(), added.dataVersion);
      expect(kept.sheets.single.name, 'Recovered text');
      expect(contentAt(kept, 'A1'), 'TextValue(=1+2)');
      w.c.undo();
      expect(w.c.page.nodes, hasLength(1));
    });

    testWidgets('a sheet name that is typed is kept too', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('B2');
      await w.run(SheetTool.renameSheet.id);
      await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'Costs');
      outside(w, 99, newer);
      await t.pump();
      await t.pump();
      expect((w.saved.sheets.single.name, theirs(w)), ('Costs', (99, RawJson.encode(newer))));
    });

    // Such a name goes to a box below; a notice has it once the sheet is gone.
    for (final (name, what) in [('a/b', 'with a sign it can\'t have'), ('n' * 40, 'that is too long')]) {
      for (final (how, isGone, end) in <(String, bool, Future<void> Function(WidgetTester, SheetWorld))>[
        ('a newer version', false, (t, w) async => outside(w, 99, newer)),
        ('a page switch', false, (t, w) async => w.c.commitOpenEditors()),
        ('the box taken away', true, (t, w) => t.pumpWidget(
          const MaterialApp(debugShowCheckedModeBanner: false, home: Scaffold()),
        )),
      ]) {
        testWidgets('$how, and a sheet name $what: ${isGone ? 'a notice' : 'a new box'} has it', (t) async {
          final w = SheetWorld(t, start);
          await w.pump();
          await w.click('B2');
          await w.run(SheetTool.renameSheet.id);
          await t.enterText(find.byKey(const ValueKey('sheet-name-field')), name);
          await end(t, w);
          await t.pump(const Duration(minutes: 5));
          await t.pump(const Duration(seconds: 1));
          if (!isGone) {
            final added = w.c.page.nodes.last as BoxRecord;
            expect(w.c.page.nodes, hasLength(2));
            final kept = const SheetCodec().decode(added.data!.decode(), added.dataVersion);
            expect(contentAt(kept, 'A1'), 'TextValue($name)');
            return;
          }
          expect(find.byKey(const ValueKey('typed-text-notice')), findsOneWidget);
          expect(find.textContaining('What you typed isn\'t saved.'), findsOneWidget);
          expect(find.text(name), findsOneWidget);
          expect(find.text('Copy'), findsOneWidget);
          expect(w.c.page.nodes, hasLength(1));
        });
      }
    }

    testWidgets('a draft that changed nothing adds no box', (t) async {
      final w = await typing(t, text: 'e');
      outside(w, 99, newer);
      await t.pump();
      await t.pump();
      expect(w.c.page.nodes, hasLength(1));
    });
  });

  testWidgets('a first key in the frame that seals the sheet is recorded in it, and it is said', (t) async {
    final w = SheetWorld(t, start);
    await w.pump();
    await w.click('B2');
    w.c.applyExternal(
      w.c.page.replaceNode(w.record.withSeal(BoxSeal(rev: w.record.rev, at: 5, by: 'steward'))),
      save: false,
    );
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
    await t.pump();
    expect((w.state.draft, find.byKey(sheetCellEditorKey).evaluate().length), (null, 0));
    expect((w.cell('B2'), w.record.isCertifiedSeal), ('e', true));
    final kept = readNode(w.record.conflicts.single.node!, fallbackId: w.id) as BoxRecord;
    expect(kept.data!.text, contains('"q"'));
    expect(find.text("This sheet can't be changed now."), findsOneWidget);
  });

  testWidgets('a first key in the frame that deletes the sheet brings it back, and typing goes on', (t) async {
    final w = SheetWorld(t, start);
    await w.pump();
    await w.click('B2');
    w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
    await t.pump();
    expect((w.cell('B2'), w.record.conflicts.single.deleted), ('q', true));
  });

  testWidgets('a first key in the frame of another change is never written over it', (t) async {
    final w = SheetWorld(t, start);
    await w.pump();
    await w.click('B2');
    w.outside(edited(start, (c) => c.commitText(at(start, 'A3'), 'theirs')));
    await t.sendKeyEvent(LogicalKeyboardKey.keyQ, character: 'q');
    await t.pump();
    expect((w.draftText, w.shown('A3')), ('q', 'theirs'));
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('A3'), w.cell('B2')), ('theirs', 'q'));
    // And when the same cell was changed.
    await w.click('B2');
    w.outside(edited(w.saved, (c) => c.commitText(at(start, 'B2'), 'theirs too')));
    await t.sendKeyEvent(LogicalKeyboardKey.keyR, character: 'r');
    await t.pump();
    await w.key(LogicalKeyboardKey.enter);
    expect(w.record.data!.text, allOf(contains('"r"'), contains('"theirs too"')));
  });

  testWidgets('a cell typed when the sheet is sealed is recorded in it', (t) async {
    final w = await typing(t);
    w.c.applyExternal(
      w.c.page.replaceNode(w.record.withSeal(BoxSeal(rev: w.record.rev, at: 5, by: 'steward'))),
      save: false,
    );
    await t.pump();
    expect((w.cell('B2'), w.state.draft), ('e', null));
    expect(w.record.conflicts.single.node!.text, contains('typed'));
  });

  testWidgets('Undo writes it first and takes that back; Redo leaves it open', (t) async {
    final w = await typing(t);
    w.c.undo();
    await t.pump();
    expect((w.cell('B2'), w.state.draft), ('e', null));
    await w.click('A1');
    await w.type('other');
    w.c.redo();
    await t.pump();
    expect(w.cell('B2'), 'typed');
    expect(w.draftText, 'other');
    await w.key(LogicalKeyboardKey.enter);
    expect((w.cell('A1'), w.cell('B2')), ('other', 'typed'));
  });

  group('and a delete by sync', () {
    for (final focusView in [false, true]) {
      testWidgets(focusView ? 'in Focus view' : 'on the page', (t) async {
        final w = await typing(t);
        if (focusView) {
          w.c.enterFocusView(w.id);
          await t.pump();
          await t.pump();
        }
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        expect(w.c.page.node(w.id), isNotNull, reason: 'the edit wins over the delete');
        expect(w.cell('B2'), 'typed');
        expect(w.record.conflicts.single.deleted, isTrue);
        await t.pump();
      });
    }
  });

  testWidgets('Focus view keeps it, both ways', (t) async {
    final w = await typing(t);
    final state = w.state;
    w.c.enterFocusView(w.id);
    await t.pump();
    await t.pump();
    expect(w.state, same(state));
    expect((w.draftText, w.cell('B2')), ('typed', 'e'));
    await t.tap(find.byKey(const ValueKey('leave-focus-view')), kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.pump();
    expect(w.c.focusViewId, isNull);
    expect((w.draftText, w.cell('B2')), ('typed', 'e'));
    await w.key(LogicalKeyboardKey.enter);
    expect(w.cell('B2'), 'typed');
  });

  testWidgets('leaving a Focus view that was entered from the page keeps it', (t) async {
    final w = SheetWorld(t, start);
    await w.pump();
    w.canvas.currentState!.focusCanvas();
    w.c.select(w.id);
    await t.pump();
    w.c.enterFocusView(w.id);
    await t.pump();
    await t.pump();
    await w.click('B2');
    await w.type('typed');
    await t.tap(find.byKey(const ValueKey('leave-focus-view')), kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.pump();
    await t.pump();
    expect(w.c.focusViewId, isNull);
    expect((w.draftText, w.cell('B2')), ('typed', 'e'));
    await w.key(LogicalKeyboardKey.enter);
    expect(w.cell('B2'), 'typed');
  });

  testWidgets('a page that turns read-only: it is written first', (t) async {
    final w = await typing(t);
    w.c.readOnly = true;
    await t.pump();
    await t.pump();
    expect((w.cell('B2'), w.shown('B2')), ('typed', 'typed'));
    w.c.readOnly = false;
    await t.pump();
    await t.pump();
    expect((w.state.draft, w.cell('B2')), (null, 'typed'));
  });

  group('a sheet name that is typed', () {
    Future<SheetWorld> naming(WidgetTester t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('B2');
      await w.run(SheetTool.renameSheet.id);
      await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'Costs');
      return w;
    }

    testWidgets('is written by commitOpenEditors (a page switch, an exit), once', (t) async {
      final w = await naming(t);
      w.c.commitOpenEditors();
      expect(w.saved.sheets.single.name, 'Costs');
      await t.pump();
      expect(find.byKey(const ValueKey('sheet-name-field')), findsNothing);
      expect(w.c.hasOpenEditorCommits, isFalse);
      w.c.undo();
      expect(w.c.canUndo, isFalse, reason: 'one step');
    });

    testWidgets('is written when the page turns read-only', (t) async {
      final w = await naming(t);
      w.c.readOnly = true;
      await t.pump();
      await t.pump();
      expect(w.saved.sheets.single.name, 'Costs');
    });

    testWidgets('is written when its box is taken away', (t) async {
      final w = await naming(t);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      expect(w.saved.sheets.single.name, 'Costs');
    });

    testWidgets('is dropped by Escape, and no commit is left', (t) async {
      final w = await naming(t);
      await w.key(LogicalKeyboardKey.escape);
      expect(w.c.hasOpenEditorCommits, isFalse);
      w.c.commitOpenEditors();
      expect(w.saved.sheets.single.name, isNot('Costs'));
    });
  });

  group('a sheet name nobody typed in, and a rename from sync:', () {
    final formulas = boxOf([
      sheetJson([
        ['1'],
      ], name: 'Main'),
      sheetJson([
        [
          {'f': '=Main!A1'},
        ],
      ], name: 'Other'),
    ]);

    Future<SheetWorld> renamed(WidgetTester t) async {
      final w = SheetWorld(t, formulas);
      await w.pump();
      await w.click('A1');
      await w.run(SheetTool.renameSheet.id);
      w.outside(edited(w.saved, (c) => c.renameSheet(0, 'Budget')));
      await t.pump();
      await t.pump();
      expect(find.byKey(sheetNameFieldKey), findsOneWidget);
      return w;
    }

    void expectTheirs(SheetWorld w) {
      expect(w.saved.sheets.first.name, 'Budget');
      expect(w.cell('Other!A1'), '=Budget!A1');
      expect(w.c.canUndo, isFalse, reason: 'nothing is written');
    }

    testWidgets('a click on a cell leaves theirs', (t) async {
      final w = await renamed(t);
      await w.click('B2');
      expect(find.byKey(sheetNameFieldKey), findsNothing);
      expectTheirs(w);
    });

    testWidgets('so does commitOpenEditors', (t) async {
      final w = await renamed(t);
      w.c.commitOpenEditors();
      expectTheirs(w);
      await t.pump();
    });

    testWidgets('so does a box that is taken away', (t) async {
      final w = await renamed(t);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      expectTheirs(w);
    });

    testWidgets('a name that is typed is still written', (t) async {
      final w = await renamed(t);
      await t.enterText(find.byKey(sheetNameFieldKey), 'Costs');
      await w.click('B2');
      expect((w.saved.sheets.first.name, w.cell('Other!A1')), ('Costs', '=Costs!A1'));
    });
  });

  testWidgets('a type that is disallowed: it is written first', (t) async {
    final w = await typing(t);
    w.c.disallowedTypes = {SheetCodec.id};
    await t.pump();
    expect(find.byType(SheetBoxView), findsNothing);
    expect(w.cell('B2'), 'typed');
  });

  testWidgets('a page that changes another cell disallows the type: both are kept, and nothing is read after', (t) async {
    final w = await typing(t);
    final theirs = commitBox(
      w.record,
      const SheetCodec(),
      edited(start, (c) => c.commitText(at(start, 'A3'), 'theirs')),
      device: 'other',
      at: 1900000000000,
    );
    final read = w.codec.decodes;
    w.c.applyExternal(
      w.c.page.withMeta(w.c.page.meta.withBoxType(SheetCodec.id, false)).replaceNode(theirs),
      save: false,
    );
    w.c.disallowedTypes = {SheetCodec.id};
    await t.pump();
    await t.pump();
    expect((w.cell('B2'), w.cell('A3')), ('typed', 'g'));
    expect(w.record.conflicts.single.node, theirs.toRaw());
    expect(w.codec.decodes, read, reason: 'a disallowed box is not decoded');
  });

  testWidgets('over a cap: Enter keeps it with the reason; the host\'s commit writes it', (t) async {
    final w = await typing(t);
    final long = 'x' * 32768;
    await t.enterText(find.byKey(sheetCellEditorKey), long);
    await w.key(LogicalKeyboardKey.enter);
    expect(find.text('A cell holds 32,767 characters.'), findsOneWidget);
    expect((w.cell('B2'), w.draftText), ('e', long));
    await w.click('A1');
    expect(w.selected, 'B2', reason: 'the draft stays where it is');
    w.c.commitOpenEditors();
    expect(w.cell('B2'), long);
  });

  group('over a cap in a new, still empty box: the box stays', () {
    final long = 'x' * 32768;
    Future<SheetWorld> left(WidgetTester t) async {
      final w = SheetWorld(t, const SheetCodec().create());
      await w.pump();
      await w.click('A1');
      await w.type('x');
      await t.enterText(find.byKey(sheetCellEditorKey), long);
      await w.key(LogicalKeyboardKey.enter);
      await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.c.page.node(w.id), isNotNull);
      expect(w.draftText, long);
      return w;
    }

    testWidgets('with the text the host then asks for', (t) async {
      final w = await left(t);
      w.c.commitOpenEditors();
      await t.pump();
      expect(w.cell('A1'), long);
    });

    testWidgets('until the draft is dropped and the box is left', (t) async {
      final w = await left(t);
      await t.tap(find.byKey(sheetCellEditorKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await w.key(LogicalKeyboardKey.escape);
      expect(w.c.page.node(w.id), isNotNull, reason: 'it has the keyboard');
      await t.tap(find.byKey(outsideKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump();
      expect(w.c.page.node(w.id), isNull, reason: 'nothing was typed in the end');
    });
  });
}
