// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A cut and a paste move cells: their formulas stay, and the references to them
// follow. Whatever isn't a move is a copy.

import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_core/noted_core.dart' show Bounds, commitBox, createBox;

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

Map<String, Object?> f(String source) => {'f': source};

void main() {
  Future<SheetWorld> open(WidgetTester t, SheetData data) async {
    final w = SheetWorld(t, data);
    await w.pump();
    return w;
  }

  Future<void> select(SheetWorld w, String range) async {
    final ends = range.split(':');
    ends.length == 1 ? await w.click(range) : await w.drag(w.place(ends.first), w.place(ends.last));
  }

  Future<void> cut(SheetWorld w, String range) async {
    await select(w, range);
    await w.key(LogicalKeyboardKey.keyX, ctrl: true);
  }

  Future<void> paste(SheetWorld w, String at) async {
    await w.click(at);
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
  }

  final numbers = box([
    [10, f('=A1*2'), f('=B1+1')],
    [20],
    [30],
  ]);

  group('a cut clears the cells only', () {
    final data = box([
      ['a', 'b'],
      ['c', 'd'],
    ]);

    testWidgets('when the clipboard has them; else it says so', (t) async {
      final w = SheetWorld(t, data)..clipboardFails = true;
      await w.pump();
      final before = w.json;
      await cut(w, 'A1:B1');
      expect((w.json == before, w.c.canUndo), (true, false));
      expect(w.state.notice, "The clipboard can't be used now. Nothing was copied.");
      expect(w.module.clip, isNull);

      await w.run(SheetTool.copyCells.id);
      expect(w.state.notice, "The clipboard can't be used now. Nothing was copied.");
      expect(w.module.clip, isNull);

      w.clipboardFails = false;
      await cut(w, 'A1:B1');
      expect((w.cell('A1'), w.cell('B1'), w.clipboard, w.state.notice), ('', '', 'a\tb\r\n', null));
    });

    final changes = <String, void Function(SheetWorld w)>{
      'the cells': (w) => w.outside(changed(SheetCommands(data).commitText(at(data, 'A1'), 'theirs')).data),
      'their place': (w) => w.outside(changed(SheetCommands(data).insertRows(0, 0, 1)).data),
      'the page\'s rights': (w) => w.c.readOnly = true,
    };
    for (final MapEntry(key: what, value: change) in changes.entries) {
      testWidgets('while they are what was copied: $what changed', (t) async {
        final w = SheetWorld(t, data)..clipboardWait = Completer();
        await w.pump();
        await cut(w, 'A1:B1');
        expect(w.json, contains('"a"'), reason: 'the clipboard hasn\'t got them yet');
        change(w);
        final before = w.json;
        await t.pump();
        w.clipboardWait!.complete();
        await t.pump();
        await t.pump();
        expect(w.json, before);
        expect(w.clipboard, 'a\tb\r\n');
        if (what != 'the page\'s rights') expect(w.state.notice, sheetChangedNotice);
      });
    }

    testWidgets('that were copied, wherever the selection is by then', (t) async {
      final w = SheetWorld(t, data)..clipboardWait = Completer();
      await w.pump();
      await cut(w, 'A1');
      await w.click('B2');
      w.clipboardWait!.complete();
      await t.pump();
      await t.pump();
      expect((w.cell('A1'), w.cell('B2'), w.selected), ('', 'd', 'B2'));
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      expect(w.cell('B2'), 'a');
    });

    testWidgets('formulas too, while another program owns the clipboard', (t) async {
      final w = await open(t, numbers);
      w.clipboardIsOurs = false;
      await cut(w, 'B1');
      expect((w.cell('B1'), w.clipboard, w.state.notice), ('', '20\r\n', null));
      await paste(w, 'B2');
      expect(w.cell('B2'), '=A1*2');
    });
  });

  // What a cut clears must be on the clipboard, or kept for the paste.
  group('a cut whose cells were not kept', () {
    void fail(String how) => how == 'HTML'
        ? SheetClipboard.readHtml = (() async => '<b>elsewhere</b>')
        : SheetClipboard.changeCount = (() async => how == 'null' ? null : throw PlatformException(code: '0'));

    for (final how in ['null', 'error', 'HTML']) {
      testWidgets('leaves a formula, and says so ($how)', (t) async {
        final w = await open(t, numbers);
        fail(how);
        await cut(w, 'A1:B1');
        expect((w.cell('A1'), w.cell('B1'), w.clipboard), ('10', '=A1*2', '10\t20\r\n'));
        expect(w.state.notice, "The clipboard can't be used now. Nothing was cut.");
        await paste(w, 'A3');
        expect((w.cell('A3'), w.cell('B3')), ('10', '20'));
      });
    }

    // Another program's copy, without HTML, just before or after the number of
    // the clipboard is read for the first time.
    for (final (what, text, before) in [
      ('another text, before its number is read', 'elsewhere', true),
      ('another text, once its number is read', 'elsewhere', false),
      ("another program's same text, once its number is read", '10\t20\r\n', false),
    ]) {
      testWidgets('leaves a formula when the clipboard has $what', (t) async {
        final w = await open(t, numbers);
        final count = SheetClipboard.changeCount!;
        void copyElsewhere() {
          w
            ..clipboard = text
            ..clipboardChanges += 1;
        }

        SheetClipboard.changeCount = () async {
          SheetClipboard.changeCount = count;
          if (before) copyElsewhere();
          final number = await count();
          if (!before) copyElsewhere();
          return number;
        };
        final json = w.json;
        await cut(w, 'A1:B1');
        expect((w.clipboard, w.clipboardChanges), (text, 2), reason: 'control: both copies');
        expect(w.json, json);
        expect(w.state.notice, "The clipboard can't be used now. Nothing was cut.");
        await paste(w, 'A3');
        expect((w.cell('A3'), w.cell('B3')), text == 'elsewhere' ? (text, '') : ('10', '20'));
      });
    }

    testWidgets("leaves a formula when the clipboard's text can't be read back", (t) async {
      final w = await open(t, numbers)
        ..clipboardReadFails = true;
      final json = w.json;
      await cut(w, 'A1:B1');
      expect((w.json, w.clipboard), (json, '10\t20\r\n'));
    });

    for (final (what, value) in <(String, Object)>[
      ('a number with more digits than it shows', {'v': 1 / 3, 's': 0}),
      ('a text that is typed as a number', '5'),
    ]) {
      testWidgets('leaves $what', (t) async {
        final w = await open(t, box([[value]], styles: [{'n': {'k': 'number', 'p': 2}}]));
        fail('null');
        final before = w.json;
        await cut(w, 'A1');
        expect(w.json, before);
      });
    }

    testWidgets('clears what the text has whole (guard)', (t) async {
      final w = await open(t, box([['a', 10, true]]));
      fail('null');
      await cut(w, 'A1:C1');
      expect((w.cell('A1'), w.cell('B1'), w.cell('C1'), w.state.notice), ('', '', '', null));
      expect(w.clipboard, 'a\t10\tTRUE\r\n');
    });
  });

  group('where the clipboard has no number,', () {
    testWidgets('a copy and a cut keep their formulas', (t) async {
      final w = await open(t, numbers);
      SheetClipboard.changeCount = null;
      await select(w, 'B1');
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      await paste(w, 'B2');
      expect(w.cell('B2'), '=A2*2');
      await cut(w, 'B1');
      expect((w.cell('B1'), w.state.notice), ('', null));
      await paste(w, 'B3');
      expect(w.cell('B3'), '=A1*2');
    });

    testWidgets("another program's HTML with the same text is pasted as text", (t) async {
      final w = await open(t, numbers);
      SheetClipboard.changeCount = null;
      await select(w, 'B1');
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      SheetClipboard.readHtml = () async => '<b>20</b>';
      await paste(w, 'B2');
      expect(w.cell('B2'), '20');
    });
  });

  group('the same text copied by another program is pasted as text:', () {
    for (final (what, count) in [('a later copy', 5), ('another program owns the clipboard', null)]) {
      testWidgets(what, (t) async {
        final w = await open(t, numbers);
        await select(w, 'B1');
        await w.key(LogicalKeyboardKey.keyC, ctrl: true);
        expect(w.clipboard, '20\r\n');
        SheetClipboard.changeCount = () async => count;
        await paste(w, 'B2');
        expect(w.cell('B2'), '20');
      });
    }

    testWidgets('with HTML, copied before the number of the first copy was read', (t) async {
      final w = await open(t, numbers);
      await select(w, 'B1');
      // Noted never writes HTML.
      SheetClipboard.readHtml = () async => '<b>20</b>';
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      await paste(w, 'B2');
      expect(w.cell('B2'), '20');
    });
  });

  group('a paste that waits for the clipboard', () {
    final data = boxOf([
      sheetJson([
        [10, f('=A1*2')],
      ]),
      sheetJson([
        [1],
        [2],
      ], name: 'Other'),
    ]);

    // Has [what] on the clipboard, and asks for a paste in C1 of the other sheet.
    Future<SheetWorld> begin(WidgetTester t, String what) async {
      final w = await open(t, data);
      switch (what) {
        case 'text':
          await w.click('B1');
          w.clipboard = 'pasted';
        case 'copied cells':
          await select(w, 'B1');
          await w.key(LogicalKeyboardKey.keyC, ctrl: true);
        case 'cut cells':
          await cut(w, 'B1');
      }
      await w.key(LogicalKeyboardKey.pageDown, ctrl: true);
      expect(w.state.sheet, 1);
      w.clipboardReadWait = Completer();
      await paste(w, 'C1');
      return w;
    }

    Future<void> answer(WidgetTester t, SheetWorld w) async {
      w.clipboardReadWait!.complete();
      await t.pump();
      await t.pump();
    }

    final changes = <String, SheetOutcome Function(SheetData data)>{
      'the cell': (data) => SheetCommands(data).commitText(at(data, 'Other!C1'), 'theirs'),
      'its place': (data) => SheetCommands(data).insertRows(1, 0, 1),
      'its sheet, which went,': (data) => SheetCommands(data).deleteSheet(1),
    };
    for (final what in ['text', 'copied cells', 'cut cells']) {
      for (final MapEntry(key: where, value: change) in {
        ...changes,
        if (what == 'cut cells')
          'the sheet they were cut from': (SheetData data) => SheetCommands(data).insertRows(0, 0, 1),
      }.entries) {
        testWidgets('writes no $what when $where changed', (t) async {
          final w = await begin(t, what);
          w.outside(changed(change(w.saved)).data);
          await t.pump();
          final before = w.json;
          await answer(t, w);
          expect(w.json, before);
          expect(w.state.notice, sheetChangedNotice);
        });
      }
    }

    testWidgets('writes nothing over what the user typed since', (t) async {
      final w = await begin(t, 'text');
      await w.type('mine');
      await w.key(LogicalKeyboardKey.enter);
      await answer(t, w);
      expect((w.cell('Other!C1'), w.state.notice), ('mine', sheetChangedNotice));
    });

    testWidgets('writes nothing beside a text that is still open', (t) async {
      final w = await begin(t, 'text');
      final before = w.json;
      await w.type('mine');
      await answer(t, w);
      expect((w.draftText, w.json == before, w.state.notice), ('mine', true, sheetChangedNotice));
    });

    testWidgets('writes where it was asked for, whatever another sheet has by then', (t) async {
      final w = await begin(t, 'text');
      w.outside(changed(SheetCommands(w.saved).commitText(at(w.saved, 'A1'), 'theirs')).data);
      await t.pump();
      await w.click('A2');
      await answer(t, w);
      expect((w.cell('A1'), w.cell('Other!C1'), w.cell('Other!A2')), ('theirs', 'pasted', '2'));
      expect(w.state.notice, isNull);
    });

    testWidgets('still moves cut cells after an edit here that leaves them cut', (t) async {
      final w = await begin(t, 'cut cells');
      await w.key(LogicalKeyboardKey.pageUp, ctrl: true);
      await w.click('A3');
      await w.type('note');
      await w.key(LogicalKeyboardKey.enter);
      await answer(t, w);
      expect((w.cell('A3'), w.cell('Other!C1'), w.state.notice), ('note', '=Main!A1*2', null));
    });

    testWidgets('refuses each paste that waits when the cut sheet changed', (t) async {
      final w = await begin(t, 'cut cells');
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await paste(w, 'C5');
      w.outside(changed(SheetCommands(w.saved).insertRows(0, 0, 1)).data);
      await t.pump();
      final before = w.json;
      await answer(t, w);
      await t.pump();
      expect((w.json == before, w.state.notice), (true, sheetChangedNotice));
    });

    testWidgets('moves once, and the next one that waits copies', (t) async {
      final w = await begin(t, 'cut cells');
      await paste(w, 'D2');
      await answer(t, w);
      await t.pump();
      expect((w.cell('Other!C1'), w.cell('Other!D2'), w.state.notice), ('=Main!A1*2', '=C2*2', null));
    });
  });

  group('while the clipboard is awaited, the next key press waits for its turn:', () {
    // The write is done before the read, and the page shows what came of each.
    Future<void> answer(WidgetTester t, SheetWorld w) async {
      for (final wait in [w.clipboardWait, w.clipboardReadWait]) {
        wait?.complete();
        for (var i = 0; i < 4; i++) {
          await t.pump();
        }
      }
    }

    Future<SheetWorld> held(WidgetTester t, SheetData data) async {
      final w = await open(t, data);
      return w
        ..clipboardWait = Completer()
        ..clipboardReadWait = Completer();
    }

    testWidgets('a paste moves what the cut before it took', (t) async {
      final w = await held(t, numbers);
      await cut(w, 'B1');
      await paste(w, 'B3');
      await w.click('A5');
      await answer(t, w);
      expect((w.cell('B1'), w.cell('B3'), w.cell('C1'), w.cell('A5')), ('', '=A1*2', '=B3+1', ''));
      expect(w.state.notice, isNull);
      w.c.undo();
      w.c.undo();
      await t.pump();
      expect(w.saved, numbers);
    });

    testWidgets('two pastes, each in its place', (t) async {
      final w = await held(t, numbers);
      w.clipboard = 'x';
      await paste(w, 'A5');
      await paste(w, 'B5');
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await answer(t, w);
      expect((w.cell('A5'), w.cell('B5'), w.state.notice), ('x', 'x', null));
    });

    testWidgets('a cut of what the paste before it wrote', (t) async {
      final w = await held(t, numbers);
      w.clipboard = 'x';
      await paste(w, 'A1');
      await w.key(LogicalKeyboardKey.keyX, ctrl: true);
      await answer(t, w);
      expect((w.cell('A1'), w.clipboard, w.state.notice), ('', 'x\r\n', null));
    });

    testWidgets('a paste in another box has what was copied', (t) async {
      final w = await open(t, numbers);
      final first = w.id;
      final other = commitBox(createBox(w.codec, const Bounds(700, 20, 400, 300)), w.codec, numbers);
      w.c.insertBox(other);
      await t.pump();
      await t.pump();
      w
        ..clipboard = 'old'
        ..clipboardWait = Completer();
      await select(w, 'A1');
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      w.id = other.id;
      await paste(w, 'A5');
      await answer(t, w);
      expect(w.cell('A5'), '10');
      w.id = first;
      expect(w.saved, numbers);
    });

    testWidgets('a paste after a cut or a paste that failed', (t) async {
      final w = await held(t, numbers);
      w
        ..clipboard = 'x'
        ..clipboardFails = true;
      await cut(w, 'A1');
      await paste(w, 'A5');
      await answer(t, w);
      expect((w.cell('A1'), w.cell('A5')), ('10', 'x'));

      w
        ..clipboardReadWait = Completer()
        ..clipboardReadFails = true;
      await paste(w, 'B5');
      await cut(w, 'A2');
      w.clipboardFails = false;
      w.clipboardReadWait!.complete();
      for (var i = 0; i < 4; i++) {
        await t.pump();
      }
      expect(t.takeException(), isNull);
      expect((w.cell('B5'), w.cell('A2'), w.clipboard), ('', '', '20\r\n'));
    });

    testWidgets('neither is done over another edit since', (t) async {
      final w = await held(t, numbers);
      await cut(w, 'B1');
      await paste(w, 'B3');
      w.outside(changed(SheetCommands(w.saved).commitText(at(w.saved, 'B3'), 'theirs')).data);
      await t.pump();
      final before = w.json;
      await answer(t, w);
      expect((w.json == before, w.state.notice), (true, sheetChangedNotice));
    });

    final both = boxOf([
      sheetJson([
        [10, f('=A1*2')],
      ]),
      sheetJson([
        [1],
      ], name: 'Other'),
    ]);

    for (final key in [LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyC]) {
      final isCut = key == LogicalKeyboardKey.keyX;
      testWidgets('a paste elsewhere isn\'t done after a ${isCut ? 'cut' : 'copy'} that was refused', (t) async {
        final w = await held(t, both);
        w.clipboard = 'old';
        // The first one is in the way of the second.
        await select(w, 'A1');
        await w.key(LogicalKeyboardKey.keyC, ctrl: true);
        await select(w, 'B1');
        await w.key(key, ctrl: true);
        await w.key(LogicalKeyboardKey.pageDown, ctrl: true);
        await paste(w, 'C1');
        await w.key(LogicalKeyboardKey.keyV, ctrl: true);
        w.outside(changed(SheetCommands(w.saved).insertRows(0, 0, 1)).data);
        await t.pump();
        final before = w.json;
        await answer(t, w);
        expect((w.json == before, w.state.notice), (true, sheetChangedNotice));
      });
    }

    testWidgets('a paste elsewhere isn\'t a copy when the cut could only copy', (t) async {
      final w = await held(t, both);
      await cut(w, 'B1');
      await w.key(LogicalKeyboardKey.pageDown, ctrl: true);
      await paste(w, 'C1');
      w.outside(changed(SheetCommands(w.saved).insertRows(0, 0, 1)).data);
      await t.pump();
      final before = w.json;
      await answer(t, w);
      expect((w.json == before, w.state.notice), (true, sheetChangedNotice));
    });

    testWidgets('a paste has the last of a cut and a copy', (t) async {
      final w = await held(t, both);
      await cut(w, 'B1');
      await select(w, 'A1');
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      await paste(w, 'A3');
      await cut(w, 'A1');
      await paste(w, 'A4');
      await answer(t, w);
      await answer(t, w..clipboardWait = null..clipboardReadWait = null);
      expect((w.cell('A1'), w.cell('B1'), w.cell('A3'), w.cell('A4')), ('', '', '10', '10'));
      expect(w.state.notice, isNull);
    });

    testWidgets('a paste after a cut of blank cells', (t) async {
      final w = await held(t, both);
      await cut(w, 'D5');
      await paste(w, 'A1');
      await answer(t, w);
      expect((w.cell('A1'), w.state.notice), ('', null));
    });
  });

  group('a cut on macOS, where a write that failed says it is done,', () {
    testWidgets('clears the cells only when the clipboard has them', (t) async {
      final w = await open(t, numbers);
      w
        ..clipboard = 'x'
        ..clipboardIgnores = true;
      final before = w.json;
      Future<void> cutOnce() async {
        await select(w, 'A1');
        await w.run(SheetTool.cut.id);
        await t.pump();
        await t.pump();
      }

      await cutOnce();
      expect(w.clipboardReads, 1);
      expect((w.json == before, w.module.clip, w.selected), (true, null, 'A1'));
      expect(w.state.notice, "The clipboard can't be used now. Nothing was copied.");
      w.clipboardIgnores = false;
      await cutOnce();
      expect((w.cell('A1'), w.clipboard, w.state.notice), ('', '10\r\n', null));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('and elsewhere it reads the text back once, for the cells it keeps', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'A1');
      expect((w.cell('A1'), w.clipboardReads), ('', 1));
    }, variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.linux}));
  });

  testWidgets('a cut formula keeps its references, and its reader follows it', (t) async {
    final w = await open(t, numbers);
    await cut(w, 'B1');
    await paste(w, 'B3');
    expect((w.cell('B1'), w.cell('B3'), w.cell('C1')), ('', '=A1*2', '=B3+1'));
    expect((w.shown('B3'), w.shown('C1')), ('20', '21'));
  });

  testWidgets('the paste is one step, undone and redone exactly', (t) async {
    final w = await open(t, numbers);
    await cut(w, 'B1');
    final before = w.saved;
    await paste(w, 'B3');
    final after = w.saved;
    w.c.undo();
    await t.pump();
    expect(w.saved, before);
    w.c.redo();
    await t.pump();
    expect(w.saved, after);
    w.c.undo();
    w.c.undo();
    await t.pump();
    expect(w.saved, numbers);
  });

  testWidgets('after undo of the paste, a paste moves again', (t) async {
    final w = await open(t, numbers);
    await cut(w, 'B1');
    await paste(w, 'B3');
    w.c.undo();
    await t.pump();
    await paste(w, 'B2');
    expect((w.cell('B2'), w.cell('B3'), w.cell('C1')), ('=A1*2', '', '=B2+1'));
  });

  testWidgets('a second paste is a copy, and takes no reference along', (t) async {
    final w = await open(t, numbers);
    await cut(w, 'B1');
    await paste(w, 'B3');
    await paste(w, 'B2');
    expect((w.cell('B2'), w.cell('B3'), w.cell('C1')), ('=A2*2', '=A1*2', '=B3+1'));
  });

  testWidgets('a copy still shifts its references', (t) async {
    final w = await open(t, numbers);
    await select(w, 'B1');
    await w.key(LogicalKeyboardKey.keyC, ctrl: true);
    await paste(w, 'B3');
    expect((w.cell('B3'), w.cell('C1')), ('=A3*2', '=B1+1'));
  });

  testWidgets('on another sheet the references name the sheet they are to', (t) async {
    final w = await open(
      t,
      boxOf([
        sheetJson([
          [10, f("=A1*2+Main!A1+'My other'!A1"), f('=B1+1')],
        ]),
        sheetJson([
          [5, f('=Main!B1+A1')],
        ], name: 'My other'),
      ]),
    );
    await cut(w, 'B1');
    w.state.run(SheetTool.addSheet);
    await t.pump();
    await t.pump();
    final added = w.saved.sheets[1].name;
    await paste(w, 'C4');
    expect(contentAt(w.saved, '$added!C4'), "=Main!A1*2+Main!A1+'My other'!A1");
    expect(contentAt(w.saved, 'C1'), '=${quoteSheetName(added)}!C4+1');
    expect(contentAt(w.saved, 'My other!B1'), '=${quoteSheetName(added)}!C4+A1');
  });

  testWidgets('a block: references inside it follow, a range partly in it stays', (t) async {
    final w = await open(
      t,
      box([
        [1, f(r'=$A$1+A3')],
        [2, f('=SUM(A1:A2)')],
        [3],
        [f('=SUM(A1:B2)'), f('=SUM(A2:A3)')],
      ]),
    );
    await cut(w, 'A1:B2');
    await paste(w, 'C2');
    expect((w.cell('D2'), w.cell('D3')), (r'=$C$2+A3', '=SUM(C2:C3)'));
    expect((w.cell('A4'), w.cell('B4')), ('=SUM(C2:D3)', '=SUM(A2:A3)'));
  });

  testWidgets('a whole column takes the references to it along', (t) async {
    final w = await open(
      t,
      box([
        [1, f('=SUM(A:A)'), null, 7],
        [2, f('=SUM(A1:A900)'), null, 8],
        [null, null, null, 9],
      ]),
    );
    await w.click('A1');
    await w.click('A1');
    final heading = w.place('A1').dx, top = w.local(0, 5).dy;
    await w.clickAt(Offset(heading, top));
    await w.key(LogicalKeyboardKey.keyX, ctrl: true);
    await w.clickAt(Offset(w.place('D1').dx, top));
    await w.key(LogicalKeyboardKey.keyV, ctrl: true);
    expect((w.cell('B1'), w.cell('B2')), ('=SUM(D:D)', '=SUM(D1:D900)'));
    expect((w.cell('D3'), w.shown('B1')), ('', '3'), reason: 'the column is replaced whole');
  });

  testWidgets('a change to another cell between them leaves it a move', (t) async {
    final w = await open(t, numbers);
    await cut(w, 'B1');
    await w.click('A5');
    await w.type('note');
    await w.key(LogicalKeyboardKey.enter);
    await w.run(SheetTool.bold.id);
    await paste(w, 'B3');
    expect((w.cell('B3'), w.cell('C1')), ('=A1*2', '=B3+1'));
  });

  group('it is a copy when', () {
    testWidgets('the cut cells were filled again', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      await w.click('B1');
      await w.type('5');
      await w.key(LogicalKeyboardKey.enter);
      await paste(w, 'B3');
      expect((w.cell('B1'), w.cell('B3'), w.cell('C1')), ('5', '=A3*2', '=B1+1'));
    });

    testWidgets('the cut was undone', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      w.c.undo();
      await t.pump();
      await paste(w, 'B3');
      expect((w.cell('B1'), w.cell('B3'), w.cell('C1')), ('=A1*2', '=A3*2', '=B1+1'));
    });

    testWidgets('rows moved since, so its place isn\'t the cut one', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      await w.click('A1');
      await w.run(SheetTool.insertRows.id);
      await paste(w, 'B4');
      expect((w.cell('B4'), w.cell('C2')), ('=A4*2', '=B2+1'));
    });

    testWidgets('the sheet has another name since', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      await w.run(SheetTool.renameSheet.id);
      await t.enterText(find.byKey(const ValueKey('sheet-name-field')), 'Costs');
      w.c.commitOpenEditors();
      await t.pump();
      expect(w.saved.sheets.single.name, 'Costs');
      await paste(w, 'B3');
      expect((w.cell('B3'), w.cell('C1')), ('=A3*2', '=B1+1'));
    });

    testWidgets('the box changed elsewhere since', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      w.outside(changed(SheetCommands(w.saved).insertRows(0, 0, 1)).data);
      await t.pump();
      await paste(w, 'B4');
      expect((w.cell('B4'), w.cell('C2')), ('=A4*2', '=B2+1'));
    });

    testWidgets('the clipboard has other text: that is pasted', (t) async {
      final w = await open(t, numbers);
      await cut(w, 'B1');
      w.clipboard = 'other';
      await paste(w, 'B3');
      expect((w.cell('B3'), w.cell('C1')), ('other', '=B1+1'));
    });
  });

  test('a formula that gets too long refuses the whole paste', () {
    var source = '=A1';
    while (source.length + 3 <= FormulaLimits.formulaLength) {
      source += '+A1';
    }
    final data = boxOf([
      sheetJson([
        [1, f(source)],
      ]),
      sheetJson([], name: 'Other'),
    ]);
    final range = rangeOf(data, 'B1:B1');
    final left = changed(SheetCommands(data).clear(range)).data;
    final clip = copyCells(ShownValues(data), range)!.cutFrom(left);
    expect(refusalOf(SheetCommands(left).pasteClip(clip, at(left, 'Other!A1'))), SheetRefusalReason.formulaTooLong);
  });

  test('random moves keep the value of every formula', () {
    var checked = 0;
    for (var seed = 0; seed < 600; seed++) {
      final random = Random(seed);
      int upTo(int count) => random.nextInt(count);
      // The cells are in A1:D6 of both sheets, and the block goes past them.
      final from = CellRange(upTo(2), upTo(5), upTo(3), 0, 0);
      final block = CellRange(from.sheet, from.top, from.left, from.top + upTo(3), from.left + upTo(3));
      final to = CellAddress(upTo(2), 10 + upTo(3), upTo(6));
      bool within(CellRange r) =>
          r.top >= block.top && r.bottom <= block.bottom && r.left >= block.left && r.right <= block.right;
      bool apart(CellRange r) =>
          r.top > block.bottom || r.bottom < block.top || r.left > block.right || r.right < block.left;
      const names = ['Main', 'Other'];
      String reference(int home) {
        while (true) {
          final sheet = upTo(2), top = upTo(6), left = upTo(4);
          final range = CellRange(sheet, top, left, top + upTo(3), left + upTo(2));
          if (sheet == block.sheet && !within(range) && !apart(range)) continue;
          String fixed() => random.nextBool() ? r'$' : '';
          String cell(int row, int column) => '${fixed()}${columnLetters(column)}${fixed()}${row + 1}';
          final name = sheet == home && random.nextBool() ? '' : '${names[sheet]}!';
          return '$name${cell(range.top, range.left)}:${cell(range.bottom, range.right)}';
        }
      }

      final data = boxOf([
        for (var sheet = 0; sheet < 2; sheet++)
          sheetJson([
            for (var row = 0; row < 6; row++)
              [
                for (var column = 0; column < 4; column++)
                  switch (upTo(5)) {
                    0 => null,
                    1 || 2 => f('=SUM(${reference(sheet)})'),
                    _ => upTo(100),
                  },
              ],
          ], name: names[sheet]),
      ]);
      final before = calculated(data);
      final left = changedOr(SheetCommands(data).clear(block), data);
      final clip = copyCells(ShownValues(data, before), block)!.cutFrom(left);
      final outcome = SheetCommands(left).pasteClip(clip, to);
      if (outcome is! SheetChanged) continue;
      final after = calculated(outcome.data);
      for (final (i, sheet) in data.sheets.indexed) {
        sheet.visitStored((row, column, cell) {
          final moved = i == block.sheet && within(CellRange(i, row, column, row, column));
          final place = moved ? (to.sheet, row - block.top + to.row, column - block.left + to.column) : (i, row, column);
          expect(after.valueAt(place.$1, place.$2, place.$3), before.valueAt(i, row, column), reason: 'seed $seed');
          checked++;
        });
      }
      final (back, redo) = outcome.undo.applyTo(outcome.data);
      expect(back, left, reason: 'seed $seed');
      expect(redo.applyTo(back).$1, outcome.data, reason: 'seed $seed');
    }
    expect(checked, greaterThan(5000));
  });
}

SheetData changedOr(SheetOutcome outcome, SheetData data) => outcome is SheetChanged ? outcome.data : data;
