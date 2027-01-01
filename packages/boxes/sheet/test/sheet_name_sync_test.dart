// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A sheet's name that is typed and not entered yet, and a change from sync: it
// is never dropped, and never replaces a name from another device unseen.

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_tabs.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';
import 'sheet_ui_support.dart';

typedef Change = SheetOutcome Function(SheetCommands c);

/// `Main` with a 1, and `Other` with a formula that reads it.
final SheetData start = boxOf([
  sheetJson([
    ['1'],
  ], name: 'Main'),
  sheetJson([
    [
      {'f': '=Main!A1'},
    ],
  ], name: 'Other'),
]);

SheetData edited(SheetData data, Change change) => changed(change(SheetCommands(data))).data;

SheetOutcome toBudget(SheetCommands c) => c.renameSheet(0, 'Budget');
SheetOutcome toCosts(SheetCommands c) => c.renameSheet(0, 'Costs');
SheetOutcome deleteMain(SheetCommands c) => c.deleteSheet(0);
SheetOutcome addCosts(SheetCommands c) => c.addSheet(name: 'Costs');

final Finder field = find.byKey(sheetNameFieldKey);
SheetData dataOf(BoxRecord box) => const SheetCodec().decode(box.data!.decode(), 1);
SheetData otherVersion(BoxRecord box, [int i = 0]) =>
    dataOf(readNode(box.conflicts[i].node!, fallbackId: 'x') as BoxRecord);
List<String> names(SheetData data) => [for (final sheet in data.sheets) sheet.name];

/// Opens the field on `Main` and types [text], if given, without entering it.
Future<SheetWorld> naming(WidgetTester t, {String? text = 'Costs', SheetData? data}) async {
  final w = SheetWorld(t, data ?? start);
  await w.pump();
  await w.click('A1');
  await w.run(SheetTool.renameSheet.id);
  if (text != null) await t.enterText(field, text);
  return w;
}

extension on SheetWorld {
  TextField get nameField => t.widget<TextField>(field);
  String get typed => nameField.controller!.text;
  SheetTabs get tabs => t.widget<SheetTabs>(find.byType(SheetTabs));

  /// The page of another device that made [change] to [base].
  NotedPage theirs(NotedPage base, Change change) {
    final box = base.node(id)! as BoxRecord;
    return base.replaceNode(
      commitBox(box, const SheetCodec(), edited(dataOf(box), change), device: 'other', at: 1900000000000),
    );
  }

  /// Takes [theirs] in as the notebook does: merged with the page first.
  void sync(NotedPage base, NotedPage theirs) =>
      c.applyExternal(mergePage(base, c.page, theirs, c.modules.codecs, theirsTime: 1).page);

  void outsideChange(Change change) => sync(c.page, theirs(c.page, change));

  /// Gives the page the box as [version] of the data, whatever is in it.
  void replacedBy(int version, Object? data) => c.applyExternal(
    c.page.replaceNode(
      record.withContent(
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

  Future<void> settle() async {
    await t.pump();
    await t.pump();
  }

  Future<void> enter() async {
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle();
  }

  Future<void> leave() async {
    await t.tap(find.byKey(outsideKey));
    await settle();
  }

  /// The boxes beside the sheet, each with the text in its first cell.
  List<String> get beside => [
    for (final n in c.page.nodes)
      if (n is BoxRecord && n.id != id) editTextOf(dataOf(n).sheets.single.cellAt(0, 0)),
  ];

  void expectOurs({int conflicts = 1}) {
    expect((saved.sheets.first.name, cell('Other!A1')), ('Costs', '=Costs!A1'));
    expect(record.conflicts, hasLength(conflicts));
    expect(beside, isEmpty);
  }
}

void main() {
  group('a typed name and its sheet', () {
    for (final (what, change, theirNames) in [
      ('deleted', deleteMain, ['Other']),
      ('renamed', toBudget, ['Budget', 'Other']),
    ]) {
      testWidgets('$what: one conflict keeps both versions, before the next build', (t) async {
        final w = await naming(t);
        w.outsideChange(change);
        w.expectOurs();
        expect(names(otherVersion(w.record)), theirNames);
        expect(w.c.hasOpenEditorCommits, isFalse);
        final page = w.c.page;
        await w.settle();
        expect(field, findsNothing);
        await w.leave();
        expect(w.c.page, same(page), reason: 'nothing is written later');
      });

      testWidgets('$what before the field has the keyboard', (t) async {
        final w = SheetWorld(t, start);
        await w.pump();
        await w.click('A1');
        w.commands[SheetTool.renameSheet.id]!.run();
        for (final k in 'Costs'.split('')) {
          await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: k);
        }
        w.outsideChange(change);
        w.expectOurs();
        await w.settle();
        expect(field, findsNothing);
      });

      testWidgets('$what in Focus view, which stays', (t) async {
        final w = await naming(t);
        w.c.enterFocusView(w.id);
        await w.settle();
        expect(w.typed, 'Costs');
        w.outsideChange(change);
        w.expectOurs();
        await w.settle();
        expect((field.evaluate().isEmpty, w.c.focusViewId), (true, w.id));
      });

      testWidgets('$what: Undo brings Main back and leaves the conflict', (t) async {
        final w = await naming(t);
        w.outsideChange(change);
        await w.settle();
        w.c.undo();
        await w.settle();
        expect((w.saved.sheets.first.name, w.cell('Other!A1')), ('Main', '=Main!A1'));
        expect(names(otherVersion(w.record)), theirNames);
        expect(w.c.canUndo, isFalse);
      });

      testWidgets('$what: the same page twice makes one conflict', (t) async {
        for (final advanced in [false, true]) {
          final w = await naming(t);
          final base = w.c.page, theirs = w.theirs(base, change);
          w.sync(base, theirs);
          w.sync(advanced ? theirs : base, theirs);
          w.expectOurs();
          await w.settle();
          w.sync(advanced ? theirs : base, theirs);
          w.expectOurs();
          await t.pumpWidget(const SizedBox());
        }
      });

      testWidgets('$what: a second, other change is kept too', (t) async {
        final w = await naming(t);
        final base = w.c.page, theirs = w.theirs(base, change);
        w.sync(base, theirs);
        final next = w.theirs(theirs, (c) => c.commitText(const CellAddress(0, 4, 0), 'later'));
        w.sync(theirs, next);
        expect(w.saved.sheets.first.name, 'Costs');
        expect([
          for (var i = 0; i < w.record.conflicts.length; i++)
            dataOf(readNode(w.record.conflicts[i].node!, fallbackId: 'x') as BoxRecord),
        ], contains(dataOf(next.node(w.id)! as BoxRecord)));
        await w.settle();
      });
    }

    testWidgets('a version recorded before stays recorded', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      final base = w.c.page;
      final first = w.theirs(base, (c) => c.commitText(const CellAddress(0, 4, 0), 'theirs'));
      w.c.editBox(w.id, edited(w.saved, (c) => c.commitText(const CellAddress(0, 5, 0), 'mine')));
      w.sync(base, first);
      expect(w.record.conflicts, hasLength(1));
      await w.settle();
      await w.click('A1');
      await w.run(SheetTool.renameSheet.id);
      await t.enterText(field, 'Costs');
      w.outsideChange(toBudget);
      w.expectOurs(conflicts: 2);
      await w.settle();
    });

    testWidgets('renamed to the typed name: theirs is taken, and nothing is written', (t) async {
      final w = await naming(t);
      final base = w.c.page, theirs = w.theirs(base, toCosts);
      w.sync(base, theirs);
      expect(w.record.data, (theirs.node(w.id)! as BoxRecord).data);
      expect([w.record.conflicts, w.c.canUndo, w.c.hasOpenEditorCommits], [isEmpty, false, false]);
      await w.settle();
      expect(field, findsNothing);
      expect(w.beside, isEmpty);
    });
  });

  group('resolving it:', () {
    for (final (what, change, theirCell) in [('deleted', deleteMain, '=#REF!'), ('renamed', toBudget, '=Budget!A1')]) {
      Future<SheetWorld> conflicted(WidgetTester t) async {
        final w = await naming(t);
        w.outsideChange(change);
        await w.settle();
        return w;
      }

      testWidgets('$what: keep mine', (t) async {
        final w = await conflicted(t);
        w.c.resolveKeepMine(w.id);
        await w.settle();
        w.expectOurs(conflicts: 0);
      });

      testWidgets('$what: keep theirs', (t) async {
        final w = await conflicted(t);
        w.c.resolveKeepTheirs(w.id);
        await w.settle();
        expect([w.saved.sheets.last.name, w.cell('Other!A1'), w.record.conflicts], ['Other', theirCell, isEmpty]);
        w.c.undo();
        w.expectOurs();
        await w.settle();
      });

      testWidgets('$what: keep both', (t) async {
        final w = await conflicted(t);
        w.c.resolveKeepBoth(w.id);
        await w.settle();
        final cells = {
          for (final n in w.c.page.nodes.cast<BoxRecord>()) editTextOf(dataOf(n).sheets.last.cellAt(0, 0)),
        };
        expect(cells, {'=Costs!A1', theirCell});
      });
    }
  });

  group('a field nobody typed in', () {
    testWidgets('takes the new name; a name typed then replaces it, with no conflict', (t) async {
      final w = await naming(t, text: null);
      w.outsideChange(toBudget);
      final text = w.nameField.controller!;
      expect((text.text, text.selection), ('Budget', const TextSelection(baseOffset: 0, extentOffset: 6)));
      await w.settle();
      expect((w.typed, w.nameField.focusNode!.hasPrimaryFocus), ('Budget', true));
      await t.enterText(field, 'Costs');
      await w.enter();
      w.expectOurs(conflicts: 0);
      expect(field, findsNothing);
    });

    for (final moved in [
      const TextSelection.collapsed(offset: 2),
      const TextSelection.collapsed(offset: 4),
      const TextSelection(baseOffset: 1, extentOffset: 3),
    ]) {
      testWidgets('takes it with the caret at the end once ${moved.start}-${moved.end} was picked', (t) async {
        final w = await naming(t, text: null);
        final text = w.nameField.controller!..selection = moved;
        w.outsideChange(toBudget);
        expect((text.text, text.selection), ('Budget', const TextSelection.collapsed(offset: 6)));
        await w.settle();
        expect((text.text, text.selection), ('Budget', const TextSelection.collapsed(offset: 6)));
        w.outsideChange((c) => c.renameSheet(0, 'Plans'));
        expect((text.text, text.selection), ('Plans', const TextSelection.collapsed(offset: 5)));
        await w.enter();
        expect([w.saved.sheets.first.name, w.c.canUndo], ['Plans', false]);
      });
    }

    testWidgets('a name typed before the next build replaces the name it took', (t) async {
      final w = await naming(t, text: null);
      w.outsideChange(toBudget);
      await t.enterText(field, 'Main');
      await w.enter();
      expect([w.saved.sheets.first.name, w.record.conflicts], ['Main', isEmpty]);
    });

    testWidgets('a rename after the name typed next to it still makes a conflict', (t) async {
      final w = await naming(t, text: null);
      w.outsideChange(toBudget);
      await w.settle();
      await t.enterText(field, 'Costs');
      w.outsideChange((c) => c.renameSheet(0, 'Plan'));
      w.expectOurs();
      expect(names(otherVersion(w.record)), ['Plan', 'Other']);
      await w.settle();
    });

    testWidgets('closes with its sheet, and writes nothing', (t) async {
      final w = await naming(t, text: null);
      w.outsideChange(deleteMain);
      expect(w.c.hasOpenEditorCommits, isFalse);
      await w.settle();
      expect(field, findsNothing);
      expect([names(w.saved), w.record.conflicts, w.c.canUndo], [['Other'], isEmpty, false]);
      expect(w.beside, isEmpty);
    });

    testWidgets('a rename command right after sync names the sheet it has now', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('A1');
      w.outsideChange(toBudget);
      w.commands[SheetTool.renameSheet.id]!.run();
      await w.settle();
      expect(w.typed, 'Budget');
      await w.enter();
      expect((w.saved.sheets.first.name, w.c.canUndo), ('Budget', false));
    });

    testWidgets('a rename command right after sync deleted the sheet opens none', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('A1');
      w.outsideChange(deleteMain);
      w.commands[SheetTool.renameSheet.id]!.run();
      expect(w.c.hasOpenEditorCommits, isFalse);
      await w.settle();
      expect(field, findsNothing);
      expect(names(w.saved), ['Other']);
      // The keys are the grid's again.
      await w.type('5');
      expect(w.draftText, '5');
      await w.key(LogicalKeyboardKey.escape);
    });
  });

  group('a change that leaves the name alone keeps the field, its text, selection and keyboard:', () {
    Future<void> stays(WidgetTester t, void Function(SheetWorld w) change, void Function(SheetWorld w) check) async {
      final w = await naming(t);
      final before = w.nameField, text = before.controller!;
      text.selection = const TextSelection(baseOffset: 1, extentOffset: 3);
      change(w);
      await w.settle();
      expect(w.nameField.controller, same(text));
      expect(w.nameField.focusNode, same(before.focusNode));
      expect((text.text, text.selection), ('Costs', const TextSelection(baseOffset: 1, extentOffset: 3)));
      expect(before.focusNode!.hasPrimaryFocus, isTrue);
      expect(w.record.conflicts, isEmpty);
      expect(w.c.canUndo, isFalse);
      check(w);
      await w.enter();
      expect([names(w.saved), w.record.conflicts], [contains('Costs'), isEmpty]);
      check(w);
    }

    testWidgets('the sheet is moved', (t) async {
      await stays(
        t,
        (w) => w.outsideChange((c) => c.moveSheet(0, 1)),
        (w) => expect(w.saved.sheets.first.name, 'Other'),
      );
    });

    testWidgets('another sheet is renamed', (t) async {
      await stays(
        t,
        (w) => w.outsideChange((c) => c.renameSheet(1, 'Next')),
        (w) => expect(w.saved.sheets.last.name, 'Next'),
      );
    });

    testWidgets('a cell is changed', (t) async {
      await stays(
        t,
        (w) => w.outsideChange((c) => c.commitText(const CellAddress(0, 2, 0), 'theirs')),
        (w) => expect(editTextOf(w.saved.sheets.first.cellAt(2, 0)), 'theirs'),
      );
    });

    testWidgets('the box is moved', (t) async {
      await stays(
        t,
        (w) => w.c.applyExternal(w.c.page.replaceNode(w.record.withBounds(const Bounds(60, 40, 640, 360)))),
        (w) => expect(w.record.bounds.x, 60),
      );
    });

    testWidgets('Focus view is entered and left', (t) async {
      final w = await naming(t);
      final text = w.nameField.controller;
      w.c.enterFocusView(w.id);
      await w.settle();
      expect([w.typed, w.nameField.controller], ['Costs', same(text)]);
      w.c.leaveFocusView();
      await w.settle();
      expect((w.typed, w.saved.sheets.first.name), ('Costs', 'Main'));
      expect(w.nameField.controller, same(text));
      await w.enter();
      expect(w.saved.sheets.first.name, 'Costs');
    });
  });

  group('a name that is refused', () {
    testWidgets('on Enter, for a sheet that sync brought, stays open with the reason', (t) async {
      final w = await naming(t);
      w.outsideChange(addCosts);
      await w.settle();
      expect(w.typed, 'Costs');
      await w.enter();
      expect((w.typed, hasNotice, w.saved.sheets.first.name), ('Costs', true, 'Main'));
      expect(w.nameField.focusNode!.hasPrimaryFocus, isTrue);
      await t.enterText(field, 'Costs 2');
      await w.enter();
      expect((field.evaluate().isEmpty, hasNotice, w.saved.sheets.first.name), (true, false, 'Costs 2'));
    });

    testWidgets('on Enter before the field has the keyboard stays open too', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('A1');
      w.commands[SheetTool.renameSheet.id]!.run();
      for (final k in 'Other'.split('')) {
        await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: k);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await w.settle();
      expect((w.typed, hasNotice, w.saved.sheets.first.name), ('Other', true, 'Main'));
    });

    testWidgets('closes with the reason when the keyboard leaves, and adds no box', (t) async {
      final w = await naming(t, text: 'Other');
      await w.enter();
      expect(w.typed, 'Other');
      await w.leave();
      expect([field.evaluate(), hasNotice, w.beside], [isEmpty, true, isEmpty]);
      expect((w.saved.sheets.first.name, w.c.canUndo), ('Main', false));
    });

    for (final (what, close) in <(String, void Function(SheetWorld w))>[
      ('the page is left', (w) => w.c.commitOpenEditors()),
      ('the page turns read-only', (w) => w.c.readOnly = true),
      ('its type is disallowed here', (w) => w.c.disallowedTypes = {SheetCodec.id}),
      (
        'sync disallows its type',
        (w) => w.c.applyExternal(w.c.page.withMeta(w.c.page.meta.withBoxType(SheetCodec.id, false))),
      ),
    ]) {
      // An empty name is refused too, and holds nothing.
      for (final (text, kept, how) in [
        ('Other', ['Other'], 'its text is kept in a box, once'),
        ('=[1/2]', ["'=[1/2]"], 'its text is kept as typed'),
        ('', <String>[], 'an empty one leaves no box'),
        (null, <String>[], 'an untouched one leaves no box'),
      ]) {
        for (final entered in [false, if (text == 'Other') true]) {
          testWidgets('$what${entered ? ' after Enter' : ''}: $how', (t) async {
            final w = await naming(t, text: text);
            if (entered) await w.enter();
            close(w);
            expect([w.beside, w.saved.sheets.first.name, w.c.hasOpenEditorCommits], [kept, 'Main', false]);
            w.c.commitOpenEditors();
            await w.settle();
            expect([w.beside, field.evaluate()], [kept, isEmpty]);
            await t.pumpWidget(const SizedBox());
            expect(w.beside, kept);
          });
        }
      }
    }

    testWidgets('adds no box on Undo', (t) async {
      final w = await naming(t, text: 'Other');
      w.c.undo();
      await w.settle();
      expect([w.beside, w.saved.sheets.first.name, w.c.canRedo], [isEmpty, 'Main', false]);
      expect([field.evaluate(), hasNotice], [isEmpty, true]);
    });

    for (final (what, close) in <(String, void Function(SheetWorld w))>[
      ('the host closed it', (w) => w.c.commitOpenEditors()),
      ('sync deleted its sheet', (w) => w.outsideChange(deleteMain)),
      ('sync renamed its sheet', (w) => w.outsideChange(toBudget)),
      ('sync made the box unreadable', (w) => w.replacedBy(1, {'v': 1, 'sheets': 'x'})),
    ]) {
      testWidgets('kept in a box since $what, it says so', (t) async {
        final w = await naming(t, text: 'Other');
        close(w);
        expect(w.beside, ['Other']);
        expect(w.state.notice, 'That name can\'t be used. Your text is in a new box below.');
        await w.settle();
        // The box that can't be read has no view left: the new one says it, in
        // words that are true there.
        final said = what.contains('unreadable') ? 'This text was kept: it couldn\'t go in its own box.' : sheetNameKeptNotice;
        expect(find.text(said), findsOneWidget);
      });
    }

    testWidgets('on Enter, then Escape: the reason goes too', (t) async {
      for (final focused in [true, false]) {
        final w = SheetWorld(t, start);
        await w.pump();
        await w.click('A1');
        w.commands[SheetTool.renameSheet.id]!.run();
        if (focused) {
          await w.settle();
          await t.enterText(field, 'Other');
          await w.enter();
        } else {
          for (final k in 'Other'.split('')) {
            await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: k);
          }
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
        }
        expect(w.state.notice, isNotNull);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await w.settle();
        expect([field.evaluate(), hasNotice, w.saved.sheets.first.name], [isEmpty, false, 'Main']);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('Escape leaves a notice that says something else', (t) async {
      final w = await naming(t, text: 'Other');
      await w.enter();
      w.outsideChange(addCosts);
      w.state.run(SheetTool.bold);
      expect(w.state.notice, sheetChangedNotice);
      await w.settle();
      await w.key(LogicalKeyboardKey.escape);
      expect(w.state.notice, sheetChangedNotice);
    });

    for (final (what, change) in [('deleted', deleteMain), ('renamed', toBudget)]) {
      testWidgets('its sheet $what by sync: the text goes to a box below, as typed', (t) async {
        final w = await naming(t, text: '=[1/2]');
        w.outsideChange(change);
        expect(w.beside, ["'=[1/2]"], reason: 'text, not a formula');
        expect([w.record.conflicts, w.saved], [isEmpty, edited(start, change)]);
        final added = w.c.page.nodes.last as BoxRecord;
        expect(added.bounds.y, greaterThan(w.record.bounds.bottom));
        await w.settle();
        expect(field, findsNothing);
        expect(w.beside, ["'=[1/2]"], reason: 'once');
      });
    }

    testWidgets('a taken name, its sheet deleted by sync, goes to a box too', (t) async {
      final w = await naming(t, text: 'Other');
      w.outsideChange(deleteMain);
      await w.settle();
      expect([w.beside, names(w.saved)], [
        ['Other'],
        ['Other'],
      ]);
    });

    testWidgets('an empty one leaves no box', (t) async {
      final w = await naming(t, text: '');
      w.outsideChange(deleteMain);
      await w.settle();
      expect([w.beside, names(w.saved)], [
        isEmpty,
        ['Other'],
      ]);
      expect(field, findsNothing);
    });

    testWidgets('one over a cell\'s limit goes to boxes in order, no character cut', (t) async {
      final long = '${'x' * 32766}\u{1F600}${'y' * 40000}';
      final w = await naming(t, text: long);
      w.outsideChange(deleteMain);
      expect(w.beside, hasLength(3));
      expect(w.beside.join(), long);
      expect(w.beside.map((s) => s.length), everyElement(lessThanOrEqualTo(32767)));
      expect(w.beside[1], startsWith('\u{1F600}'));
      final boxes = w.c.page.nodes.cast<BoxRecord>().toList();
      for (var i = 1; i < boxes.length; i++) {
        expect(boxes[i].bounds.y, greaterThanOrEqualTo(boxes[i - 1].bounds.bottom));
      }
      w.c.undo();
      expect(w.beside, isEmpty, reason: 'one step');
      await w.settle();
    });
  });

  group('its box', () {
    testWidgets('deleted by sync is kept with the name, and flagged', (t) async {
      final w = await naming(t);
      w.c.applyExternal(w.c.page.removeNode(w.id));
      w.expectOurs();
      expect(w.record.conflicts.single.deleted, isTrue);
      await w.settle();
      expect(field, findsNothing);
    });

    testWidgets('deleted by sync, and a name that is refused: the text is kept in a box', (t) async {
      final w = await naming(t, text: 'Other');
      w.c.applyExternal(w.c.page.removeNode(w.id));
      expect(w.c.page.node(w.id), isNull);
      expect(w.beside, ['Other']);
      await w.settle();
      expect(find.text('This text was kept: its box was deleted.'), findsOneWidget, reason: 'the new box says it: this one is gone');
    });

    testWidgets('of a type sync disallows is written first, and not read after', (t) async {
      final w = await naming(t);
      final theirs = w.theirs(w.c.page, toBudget);
      final off = theirs.withMeta(theirs.meta.withBoxType(SheetCodec.id, false));
      final read = w.codec.decodes;
      w.c.applyExternal(off);
      w.c.disallowedTypes = {SheetCodec.id};
      await w.settle();
      w.expectOurs();
      expect(w.codec.decodes, read);
    });

    for (final (what, version, data) in [
      ('a newer version', 99, {'v': 99, 'cells': 'x'}),
      ('unreadable', 1, {'v': 1, 'sheets': 'x'}),
    ]) {
      testWidgets('replaced by $what: it stays as it came, the text goes below, once', (t) async {
        final w = await naming(t);
        w.replacedBy(version, data);
        expect((w.record.data, w.record.dataVersion), (RawJson.encode(data), version));
        expect(w.beside, ['Costs']);
        await w.settle();
        expect(w.beside, ['Costs']);
      });
    }

    testWidgets('replaced by one marked encrypted: the same, and theirs is not read', (t) async {
      final w = await naming(t);
      final marked = readNode(
        RawJson.trusted(w.record.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')),
        fallbackId: w.id,
      );
      // The data is the same, so the page has to say that it was replaced.
      final other = (marked as BoxRecord).withContent(
        device: 'other',
        at: 1900000000000,
        data: RawJson.encode({'sealed': 'x'}),
        dataVersion: 1,
        snapshotText: '',
        newRev: newId(),
      );
      final read = w.codec.decodes;
      w.c.applyExternal(w.c.page.replaceNode(other));
      expect((w.record.data, w.codec.decodes), (other.data, read));
      expect(w.beside, ['Costs']);
      await w.settle();
      expect(w.beside, ['Costs']);
    });

    testWidgets('marked encrypted with nothing else changed: the same', (t) async {
      final w = await naming(t);
      final marked = readNode(
        RawJson.trusted(w.record.toRaw().text.replaceFirst('"noted":{', '"noted":{"encrypted":true,')),
        fallbackId: w.id,
      ) as BoxRecord;
      expect((marked.data, marked.rev), (w.record.data, w.record.rev));
      w.c.applyExternal(w.c.page.replaceNode(marked));
      expect(w.beside, ['Costs']);
      await w.settle();
      expect(w.beside, ['Costs']);
    });

    testWidgets('replaced by a box of another type: the same', (t) async {
      final w = await naming(t);
      final other = BoxRecord.create(
        id: w.id,
        typeId: 'x.other',
        dataVersion: 1,
        bounds: w.record.bounds,
        // A sheet's data, though it isn't for this module to read.
        data: RawJson.encode(const SheetCodec().encode(edited(start, addCosts))),
        snapshotText: 'x',
        rev: newId(),
      );
      final read = w.codec.decodes;
      w.c.applyExternal(w.c.page.replaceNode(other));
      expect([w.record.typeId, w.record.data, w.codec.decodes], ['x.other', other.data, read]);
      expect(w.beside, ['Costs']);
      await w.settle();
      expect([w.record.data, w.beside], [
        other.data,
        ['Costs'],
      ]);
    });
  });

  for (final (what, leave) in <(String, Future<void> Function(SheetWorld w))>[
    ('Enter', (w) => w.enter()),
    ('Tab', (w) => w.key(LogicalKeyboardKey.tab)),
    ('leaving the box', (w) => w.leave()),
    ('another tab', (w) async {
      await w.t.tap(find.byKey(const ValueKey('sheet-tab-1')), kind: PointerDeviceKind.mouse);
      await w.t.pumpAndSettle();
    }),
    ('a press on a cell', (w) => w.click('C3')),
  ]) {
    testWidgets('$what after a change from sync writes it once, on theirs', (t) async {
      final w = await naming(t);
      w.outsideChange((c) => c.commitText(const CellAddress(0, 4, 0), 'theirs'));
      await w.settle();
      await leave(w);
      await w.settle();
      w.expectOurs(conflicts: 0);
      expect(field, findsNothing);
      w.c.undo();
      expect((w.saved.sheets.first.name, w.cell('Main!A5'), w.c.canUndo), ('Main', 'theirs', false));
      await w.settle();
    });
  }

  testWidgets('Undo while it is open writes it and takes that back', (t) async {
    final w = await naming(t);
    w.c.undo();
    await w.settle();
    expect([w.saved.sheets.first.name, field.evaluate(), w.beside], ['Main', isEmpty, isEmpty]);
    w.c.redo();
    expect(w.saved.sheets.first.name, 'Costs');
    await w.settle();
  });

  for (final (what, end) in <(String, void Function(SheetWorld w))>[
    ('closes', (w) => w.c.commitOpenEditors()),
    ('turns read-only', (w) => w.c.readOnly = true),
  ]) {
    testWidgets('a page that $what has it written first', (t) async {
      final w = await naming(t);
      end(w);
      w.expectOurs(conflicts: 0);
      await w.settle();
      expect(field, findsNothing);
    });
  }

  testWidgets('a page that is read-only already opens none', (t) async {
    final w = SheetWorld(t, start);
    await w.pump();
    await w.click('A1');
    final rename = w.commands[SheetTool.renameSheet.id]!;
    w.c.readOnly = true;
    rename.run();
    expect(w.c.hasOpenEditorCommits, isFalse);
    await w.settle();
    expect([field.evaluate(), w.c.hasOpenEditorCommits, names(w.saved)], [
      isEmpty,
      false,
      ['Main', 'Other'],
    ]);
  });

  testWidgets('Escape after a change from sync leaves theirs', (t) async {
    final w = await naming(t);
    w.outsideChange((c) => c.renameSheet(1, 'Next'));
    await w.settle();
    await w.key(LogicalKeyboardKey.escape);
    expect([names(w.saved), w.c.canUndo, field.evaluate()], [
      ['Main', 'Next'],
      false,
      isEmpty,
    ]);
  });

  testWidgets('a change to another box, or its deletion, leaves the field open', (t) async {
    final w = await naming(t);
    final other = commitBox(createBox(w.codec, const Bounds(700, 20, 640, 360)), w.codec, start);
    w.c.applyExternal(w.c.page.insertNode(other));
    await w.settle();
    final theirs = commitBox(other, w.codec, edited(start, deleteMain), device: 'other', at: 1900000000000);
    for (final page in [w.c.page.replaceNode(theirs), w.c.page.removeNode(other.id)]) {
      w.c.applyExternal(page);
      await w.settle();
      expect((w.typed, w.saved.sheets.first.name, w.c.canUndo), ('Costs', 'Main', false));
    }
    await w.enter();
    w.expectOurs(conflicts: 0);
  });

  for (final edit in [false, true]) {
    testWidgets('a cell that is typed when its sheet is renamed goes in once${edit ? ', edited' : ''}', (t) async {
      final w = SheetWorld(t, start);
      await w.pump();
      await w.click('A1');
      await w.type('5');
      w.outsideChange(toBudget);
      await w.settle();
      expect((w.draftText, w.saved.sheets.first.name), ('5', 'Budget'));
      if (edit) await t.enterText(find.byKey(sheetCellEditorKey), '6');
      await w.key(LogicalKeyboardKey.enter);
      expect((w.cell('A1'), w.saved.sheets.first.name), (edit ? '6' : '5', 'Budget'));
      expect(w.record.conflicts, isEmpty);
    });
  }

  // What sync brought is loaded before it is drawn: with a name open, or after
  // a command that was refused for it.
  group('a change from sync that isn\'t drawn yet:', () {
    /// `A`, `B` and `C`, `B` shown with A2:B3 selected.
    Future<SheetWorld> three(WidgetTester t, {SheetTool? format = SheetTool.formatDollar, bool down = false}) async {
      final rows = [
        ['1', '2', '3'],
        if (!down) ['4', '5', '6'],
        ['7', '8', '9'],
        if (down) ['4', '5', '6'],
      ];
      var data = boxOf([
        for (final name in ['A', 'B', 'C']) sheetJson(rows, name: name),
      ]);
      if (format != null) data = edited(data, (c) => c.setFormat(const CellRange(1, 1, 0, 2, 1), format.format));
      final w = SheetWorld(t, data);
      await w.pump();
      await w.click('A1');
      w.tabs.onShow(1);
      await w.settle();
      await w.click('B!A2');
      await w.key(LogicalKeyboardKey.arrowRight, shift: true);
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      expect((w.state.sheet, w.selected), (1, 'A2:B3'));
      return w;
    }

    SheetOutcome theirs(SheetCommands c) => c.commitText(const CellAddress(1, 6, 0), 'theirs');

    // Refused: the page has what sync brought and nothing else.
    Future<void> stopped(SheetWorld w, void Function() act) async {
      final page = w.c.page;
      act();
      await w.settle();
      expect([w.c.page, w.c.canUndo, w.state.draft], [same(page), false, isNull]);
      expect(find.text(sheetChangedNotice), findsOneWidget);
    }

    for (final tool in SheetTool.values.toSet().difference({
      SheetTool.cut,
      SheetTool.copyCells,
      SheetTool.paste,
      SheetTool.renameSheet,
      SheetTool.recalculate,
    })) {
      testWidgets('${tool.label} stops, and works once it is', (t) async {
        final w = await three(
          t,
          format: tool == SheetTool.formatDollar ? null : SheetTool.formatDollar,
          down: tool == SheetTool.sortAscending,
        );
        await w.run(SheetTool.renameSheet.id);
        w.outsideChange(theirs);
        await stopped(w, () => w.state.run(tool));
        w.state.run(tool);
        expect(w.c.canUndo, isTrue);
        await w.settle();
      });
    }

    testWidgets('Delete sheet, its sheet deleted, leaves the next one', (t) async {
      final w = await three(t);
      await w.run(SheetTool.renameSheet.id);
      w.outsideChange((c) => c.deleteSheet(1));
      await stopped(w, () => w.state.run(SheetTool.deleteSheet));
      expect(names(w.saved), ['A', 'C']);
    });

    testWidgets('Rename sheet, its sheet deleted, names no other', (t) async {
      final w = await three(t);
      await w.run(SheetTool.renameSheet.id);
      w.outsideChange((c) => c.deleteSheet(1));
      await stopped(w, () => w.state.run(SheetTool.renameSheet));
      expect(field, findsNothing);
    });

    for (final (what, act) in <(String, void Function(SheetTabs tabs))>[
      ('moved', (tabs) => tabs.onMove!(2, 0)),
      ('added', (tabs) => tabs.onAdd!()),
    ]) {
      testWidgets('no tab is $what', (t) async {
        final w = await three(t);
        await w.run(SheetTool.renameSheet.id);
        w.outsideChange((c) => c.moveSheet(2, 0));
        await stopped(w, () => act(w.tabs));
        expect(names(w.saved), ['C', 'A', 'B']);
      });
    }

    testWidgets('a tab\'s Rename is for the sheet it showed', (t) async {
      final w = await three(t);
      w.outsideChange((c) => c.moveSheet(2, 0));
      w.state.run(SheetTool.bold);
      w.tabs.onRename!(0);
      await w.settle();
      expect(w.typed, 'A');
      await w.key(LogicalKeyboardKey.escape);
    });

    for (final (what, act) in <(String, Future<void> Function(SheetWorld w))>[
      ('Delete', (w) => w.t.sendKeyEvent(LogicalKeyboardKey.delete)),
      ('Backspace', (w) => w.t.sendKeyEvent(LogicalKeyboardKey.backspace)),
      ('a character', (w) => w.t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'x')),
      ('F2', (w) => w.t.sendKeyEvent(LogicalKeyboardKey.f2)),
      ('Cut', (w) async => w.state.run(SheetTool.cut)),
      ('Copy', (w) async => w.state.run(SheetTool.copyCells)),
      ('Paste', (w) async => w.state.run(SheetTool.paste)),
      ('a double click', (w) async {
        for (var i = 0; i < 2; i++) {
          await w.t.tapAt(w.place('B!B2'), kind: PointerDeviceKind.mouse);
        }
      }),
      ('the formula bar', (w) => w.t.tap(find.byKey(sheetFormulaFieldKey))),
    ]) {
      testWidgets('$what after a refused command stops too', (t) async {
        final w = await three(t);
        w.clipboard = 'mine';
        w.outsideChange(theirs);
        final page = w.c.page;
        w.state.run(SheetTool.bold);
        await act(w);
        await w.settle();
        await w.settle();
        expect([w.c.page, w.c.canUndo, w.state.draft, w.clipboard], [same(page), false, isNull, 'mine']);
        expect(find.text(sheetChangedNotice), findsOneWidget);
      });
    }

    testWidgets('a column that is dragged keeps its width', (t) async {
      final w = await three(t);
      final geometry = w.state.window.geometry;
      final drag = await t.startGesture(
        w.local(w.state.window.heading + geometry.width(0), 8),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(20, 0));
      await t.pump();
      w.outsideChange(theirs);
      final page = w.c.page;
      w.state.run(SheetTool.bold);
      await drag.moveBy(const Offset(20, 0));
      await drag.up();
      await w.settle();
      expect([w.c.page, w.c.canUndo], [same(page), false]);
    });

    testWidgets('a cell and a name that are typed go on', (t) async {
      final w = await three(t, format: null);
      await w.type('5');
      w.outsideChange(theirs);
      w.state.run(SheetTool.bold);
      expect(w.cell('B!A2'), '5', reason: 'the draft is for its own cell');
      expect(w.saved.sheets[1].cellAt(1, 0)?.style?.bold, isNot(true));
      await w.settle();
      w.outsideChange((c) => c.moveSheet(2, 0));
      w.commands[SheetTool.renameSheet.id]!.run();
      await w.settle();
      await t.enterText(field, 'Costs');
      w.outsideChange(theirs);
      await w.enter();
      expect(names(w.saved), ['C', 'A', 'Costs']);
    });
  });

  // It is closed by sync or by the host, and still on screen.
  group('keys for a name that was just closed', () {
    for (final (closed, name, close) in <(String, String, void Function(SheetWorld w))>[
      ('with a conflict', 'Co', (w) => w.outsideChange(toBudget)),
      ('and kept in a box', 'Other', (w) => w.outsideChange(toBudget)),
      ('and kept beside a newer box', 'Co', (w) => w.replacedBy(99, {'v': 99})),
      ('since sync gave its sheet that name', 'Costs', (w) => w.outsideChange(toCosts)),
      ('with its sheet, untouched', '', (w) => w.outsideChange(deleteMain)),
      ('by the host', 'Co', (w) => w.c.commitOpenEditors()),
      ('by the host, untouched', '', (w) => w.c.commitOpenEditors()),
    ]) {
      for (final focused in [false, true]) {
        testWidgets('$closed ${focused ? 'in the field' : 'before it has the keyboard'} don\'t reach the cells', (
          t,
        ) async {
          final w = SheetWorld(t, start)..clipboard = 'mine';
          await w.pump();
          await w.click('A1');
          w.commands[SheetTool.renameSheet.id]!.run();
          if (focused) await w.settle();
          if (focused && name.isNotEmpty) await t.enterText(field, name);
          if (!focused) {
            for (final k in name.split('')) {
              await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: k);
            }
          }
          close(w);
          await t.idle();
          final page = w.c.page;
          Future<void> ctrl(LogicalKeyboardKey key) async {
            await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await t.sendKeyEvent(key);
            await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          }

          await t.sendKeyEvent(LogicalKeyboardKey.backspace);
          await t.sendKeyEvent(LogicalKeyboardKey.delete);
          await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 's');
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await ctrl(LogicalKeyboardKey.keyX);
          await ctrl(LogicalKeyboardKey.keyV);
          await t.idle();
          expect([w.c.page, w.state.draft, w.selected, w.clipboard], [same(page), isNull, 'A1', 'mine']);
          await w.settle();
          await w.settle();
          expect([w.c.page, field.evaluate().isEmpty], [same(page), true]);
          if (w.record.dataVersion != 1) return;
          await w.key(LogicalKeyboardKey.arrowDown);
          expect(w.selected, 'A2', reason: 'drawn: they work as usual');
          await w.type('5');
          await w.key(LogicalKeyboardKey.enter);
          expect(w.cell('${w.saved.sheets[w.state.sheet].name}!A2'), '5');
        });
      }
    }

    for (final (what, press) in <(String, Future<void> Function(WidgetTester t))>[
      ('Backspace', (t) => t.sendKeyEvent(LogicalKeyboardKey.backspace)),
      ('Delete', (t) => t.sendKeyEvent(LogicalKeyboardKey.delete)),
      ('a character', (t) => t.sendKeyEvent(LogicalKeyboardKey.keyA, character: 's')),
      ('Enter', (t) => t.sendKeyEvent(LogicalKeyboardKey.enter)),
    ]) {
      testWidgets('$what alone leaves A1', (t) async {
        final w = SheetWorld(t, start);
        await w.pump();
        await w.click('A1');
        w.commands[SheetTool.renameSheet.id]!.run();
        for (final k in ['C', 'o']) {
          await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: k);
        }
        w.outsideChange(toBudget);
        await press(t);
        await w.settle();
        expect([w.cell('A1'), w.state.draft, w.selected], ["'1", isNull, 'A1']);
      });
    }

    testWidgets('Cut and Paste from a menu don\'t either', (t) async {
      for (final tool in [SheetTool.cut, SheetTool.paste]) {
        final w = await naming(t);
        w.clipboard = 'mine';
        w.outsideChange(toBudget);
        w.state.run(tool);
        await w.settle();
        await w.settle();
        expect((w.cell('A1'), w.clipboard), ("'1", 'mine'));
        await t.pumpWidget(const SizedBox());
      }
    });
  });
}
