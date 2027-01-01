// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The table on the page: selection, keys, editors of every type, records,
// fields, views, search and the clipboard.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/table_selection.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// One field of [type], with a name before it.
CollectionData one(CollectionFieldType type, [Object? value]) => box(
  {
    'r1': {'text': 'First', type.name: ?value},
    'r2': {'text': 'Second'},
  },
  fields: [
    for (final field in fieldsJson)
      if ((field! as Map)['id'] == 'text' || (field as Map)['id'] == type.name) field,
  ],
);

void main() {
  Future<CollectionWorld> open(WidgetTester t, CollectionData data, {PickCollectionPage? pickPage}) async {
    final w = CollectionWorld(t, data, pickPage: pickPage);
    await w.pump();
    return w;
  }

  group('a new box', () {
    testWidgets('shows its starting points; Empty is one step, and Undo shows them again', (t) async {
      final w = await open(t, codec.create());
      expect(find.byKey(const ValueKey('collection-start-paste')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('collection-start-empty')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.saved.fields.map((field) => field.name), ['Name', 'Notes']);
      expect(find.byKey(recordTableKey), findsOneWidget);
      w.c.undo();
      await w.settle();
      expect(w.c.canUndo, isFalse);
      expect(find.byKey(const ValueKey('collection-start-empty')), findsOneWidget);
    });

    for (final start in CollectionStart.values) {
      testWidgets('begins as ${start.label}: one step, no records, and it can be worked in at once', (t) async {
        final w = await open(t, codec.create());
        final point = find.byKey(ValueKey('collection-start-${start.name}'));
        expect(find.descendant(of: point, matching: find.text(start.label)), findsOneWidget);
        await t.tap(point, kind: PointerDeviceKind.mouse);
        await w.settle();
        expect(w.saved.fields.map((field) => field.name), start.make().fields.map((field) => field.name));
        expect(w.saved.records, isEmpty);
        expect(w.editor.view!.id, w.saved.views.first.id);
        await w.clickAt(t.getCenter(find.byKey(const ValueKey('collection-add-record'))));
        await w.settle();
        expect(w.saved.records, hasLength(1));
        w.c
          ..undo()
          ..undo();
        await w.settle();
        expect((w.c.canUndo, point.evaluate().length), (false, 1));
      });
    }

    testWidgets('a start picked once the box has content from elsewhere changes nothing', (t) async {
      final w = await open(t, codec.create());
      w.outsideEdit((c) => c.start(CollectionStart.contacts.make()));
      final before = w.saved;
      await t.tap(find.byKey(const ValueKey('collection-start-inventory')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.saved, w.notice != null), (before, true));
      expect(find.byKey(recordTableKey), findsOneWidget);
    });

    testWidgets('the starting points go on a phone with text at 200 %', (t) async {
      final w = CollectionWorld(t, codec.create(), size: const Size(330, 400));
      await w.pump(touch: true, text: 2);
      expect(t.takeException(), isNull);
      final last = find.byKey(const ValueKey('collection-start-paste'));
      await t.ensureVisible(last);
      expect((last.hitTestable().evaluate().length, t.getSize(last).height >= 44), (1, true));
    });

    testWidgets('takes pasted rows, the first as names, and says what was left out', (t) async {
      final w = await open(t, codec.create());
      w.clipboard = 'Tool\tPower\r\nJigsaw\t650\r\n\t\r\nDrill\t800\r\n';
      await t.tap(find.byKey(const ValueKey('collection-start-paste')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.saved.fields.map((field) => (field.name, field.type)), [
        ('Tool', CollectionFieldType.text),
        ('Power', CollectionFieldType.number),
      ]);
      expect(w.saved.records, hasLength(2));
      expect(w.notice, '1 blank row was left out.');
    });

    testWidgets('says when there is nothing to paste, or too much', (t) async {
      final w = await open(t, codec.create());
      final paste = find.byKey(const ValueKey('collection-start-paste'));
      await t.tap(paste, kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.notice, 'Copy rows first, from a spreadsheet or a table.');
      w.clipboard = List.generate(61, (i) => 'c$i').join('\t');
      await t.tap(paste, kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.notice, contains('more than 60'));
      expect(w.saved.fields, isEmpty);
    });
  });

  group('the selection', () {
    testWidgets('follows clicks, Shift, headings and the corner', (t) async {
      final w = await open(t, small);
      await w.click('r2', 'number');
      expect(w.active, 'r2.number');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await w.click('r3', 'checkbox');
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(w.selection, const TableSelection.range(1, 1, 2, 2));
      await w.clickAt(w.heading('checkbox'));
      expect(w.selection, const TableSelection.range(0, 2, 2, 2));
      await w.clickAt(w.rowHeading('r2'));
      expect(w.selection, const TableSelection.range(1, 0, 1, 3));
      await w.drag(w.place('r1', 'text'), w.place('r2', 'number'));
      expect(w.selection, const TableSelection.range(0, 0, 1, 1));
    });

    testWidgets('moves with the keys of a grid', (t) async {
      final w = await open(t, small);
      await w.click('r1', 'text');
      Future<void> at(LogicalKeyboardKey key, String to, {bool ctrl = false, bool shift = false}) async {
        await w.key(key, ctrl: ctrl, shift: shift);
        expect(w.active, to, reason: key.keyLabel);
      }

      await at(LogicalKeyboardKey.arrowDown, 'r2.text');
      await at(LogicalKeyboardKey.arrowRight, 'r2.number');
      await at(LogicalKeyboardKey.tab, 'r2.checkbox');
      await at(LogicalKeyboardKey.tab, 'r2.number', shift: true);
      await at(LogicalKeyboardKey.enter, 'r3.number');
      await at(LogicalKeyboardKey.enter, 'r2.number', shift: true);
      await at(LogicalKeyboardKey.home, 'r2.text');
      await at(LogicalKeyboardKey.end, 'r2.choice');
      await at(LogicalKeyboardKey.home, 'r1.text', ctrl: true);
      await at(LogicalKeyboardKey.end, 'r3.choice', ctrl: true);
      await at(LogicalKeyboardKey.arrowUp, 'r1.choice', ctrl: true);
      await at(LogicalKeyboardKey.arrowLeft, 'r1.text', ctrl: true);
      await at(LogicalKeyboardKey.pageDown, 'r3.text');
      await at(LogicalKeyboardKey.pageUp, 'r1.text');
      await w.key(LogicalKeyboardKey.arrowDown, shift: true);
      expect(w.selection, const TableSelection.range(0, 0, 1, 0));
      await w.key(LogicalKeyboardKey.keyA, ctrl: true);
      expect(w.selection, const TableSelection.range(0, 0, 2, 3));
    });

    testWidgets('stays on its record when another one comes before it', (t) async {
      final w = await open(t, small);
      await w.click('r2', 'number');
      w.outsideEdit((c) => c.deleteRecords({'r1'}));
      await w.settle();
      expect((w.active, w.selection.row), ('r2.number', 0));
    });
  });

  testWidgets('everything is done with the keyboard alone', (t) async {
    final w = await open(t, codec.create());
    await t.tap(find.byKey(const ValueKey('collection-start-empty')), kind: PointerDeviceKind.mouse);
    await w.settle();
    // No pointer from here on.
    await w.key(LogicalKeyboardKey.keyN, ctrl: true, shift: true);
    await w.type('Jigsaw');
    await w.key(LogicalKeyboardKey.tab);
    await w.type('Bent foot');
    await w.enter();
    await w.key(LogicalKeyboardKey.keyN, ctrl: true, shift: true);
    await w.type('Drill');
    await w.enter();
    expect(
      [for (final record in w.saved.records) textAt(w.saved, record.id, w.saved.fields.first.id)],
      ['Jigsaw', 'Drill'],
    );
    await w.key(LogicalKeyboardKey.arrowUp, alt: true);
    expect(textAt(w.saved, w.order.first, w.saved.fields.first.id), 'Drill');
    await w.key(LogicalKeyboardKey.delete);
    expect(textAt(w.saved, w.order.first, w.saved.fields.first.id), '');
    await w.key(LogicalKeyboardKey.keyZ, ctrl: true);
    expect(textAt(w.saved, w.order.first, w.saved.fields.first.id), 'Drill');
    await w.key(LogicalKeyboardKey.keyY, ctrl: true);
    expect(textAt(w.saved, w.order.first, w.saved.fields.first.id), '');
  });

  group('the editor of', () {
    testWidgets('text and long text: Alt+Enter breaks the line, and long text has a larger field', (t) async {
      final w = await open(t, one(CollectionFieldType.longText));
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.f2);
      final low = t.getSize(find.byKey(collectionCellEditorKey)).height;
      await w.key(LogicalKeyboardKey.escape);
      await w.doubleClick('r1', 'longText');
      expect(t.getSize(find.byKey(collectionCellEditorKey)).height, greaterThan(low * 2));
      await w.retype('one');
      await w.key(LogicalKeyboardKey.enter, alt: true);
      expect(w.draftText, 'one\n');
      await w.retype('one\ntwo');
      await w.enter();
      expect((w.cell('r1', 'longText'), w.active), ('one\ntwo', 'r2.longText'));
    });

    testWidgets('a number refuses other text with what to type, and stays open', (t) async {
      final w = await open(t, one(CollectionFieldType.number));
      await w.click('r1', 'number');
      await w.type('about 12');
      await w.enter();
      expect(find.text('Type a number as 1234.5.'), findsOneWidget);
      expect((w.draftText, w.cell('r1', 'number')), ('about 12', ''));
      await w.retype('1,250');
      await w.enter();
      expect((w.cell('r1', 'number'), w.notice), ('1250', null));
    });

    testWidgets('a date takes a typed one, and one from the calendar', (t) async {
      final w = await open(t, one(CollectionFieldType.date));
      await w.click('r1', 'date');
      await w.type('24 Dec 2026');
      await w.enter();
      expect(w.cell('r1', 'date'), '2026-12-24');
      await w.key(LogicalKeyboardKey.f2);
      await t.tap(find.byKey(const ValueKey('collection-pick')), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      await t.tap(find.text('15'));
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect((w.cell('r2', 'date'), w.draft), ('2026-12-15', null));
      await w.key(LogicalKeyboardKey.arrowUp);
      expect(w.active, 'r1.date', reason: 'the records have the keyboard again');
    });

    testWidgets('a checkbox: a click on its box and Space turn it; a click beside it only selects', (t) async {
      final w = await open(t, one(CollectionFieldType.checkbox));
      await w.click('r1', 'checkbox');
      expect(w.cell('r1', 'checkbox'), '');
      await w.clickAt(w.check('r1', 'checkbox'));
      expect(w.cell('r1', 'checkbox'), 'Yes');
      await w.key(LogicalKeyboardKey.space, character: ' ');
      expect(w.cell('r1', 'checkbox'), 'No');
      await w.type('yes');
      await w.enter();
      expect(w.cell('r1', 'checkbox'), 'Yes');
    });

    testWidgets('a checkbox with a text that doesn\'t fit opens it and keeps it', (t) async {
      final w = await open(t, one(CollectionFieldType.checkbox, {'text': 'perhaps'}));
      await w.clickAt(w.check('r1', 'checkbox'));
      expect((w.cell('r1', 'checkbox'), w.draftText), ('perhaps', 'perhaps'));
    });

    testWidgets('a choice filters by the typed text, makes a new one, and moves on', (t) async {
      final w = await open(t, one(CollectionFieldType.choice));
      await w.click('r1', 'choice');
      await w.type('dr');
      expect(find.byKey(const ValueKey('collection-choice-drill')), findsOneWidget);
      expect(find.byKey(const ValueKey('collection-choice-saw')), findsNothing);
      await w.enter();
      expect((w.cell('r1', 'choice'), w.active), ('Drill', 'r2.choice'));
      await w.type('Router');
      expect(find.text('Create "Router"'), findsOneWidget);
      await w.enter();
      expect(w.cell('r2', 'choice'), 'Router');
      expect(w.saved.field('choice')!.choices.map((choice) => choice.name), ['Saw', 'Drill', 'Lamp', 'Router']);
      w.c.undo();
      await t.pump();
      expect(w.saved.field('choice')!.choices, hasLength(3), reason: 'one step');
    });

    testWidgets('a choice: the arrows and a click pick', (t) async {
      final w = await open(t, one(CollectionFieldType.choice));
      await w.click('r1', 'choice');
      await w.key(LogicalKeyboardKey.f2);
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.tab);
      expect(w.cell('r1', 'choice'), 'Drill');
      await w.doubleClick('r1', 'choice');
      await t.tap(find.byKey(const ValueKey('collection-choice-lamp')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.cell('r1', 'choice'), w.draft), ('Lamp', null));
    });

    testWidgets('a choice: an exact name wins over the first one in the list that has it', (t) async {
      final w = await open(
        t,
        box(
          {'r1': {}},
          fields: [
            {
              'id': 'c',
              'name': 'C',
              'type': 'choice',
              'options': [
                {'id': 'jig', 'name': 'Jigsaw'},
                {'id': 'saw', 'name': 'Saw'},
              ],
            },
          ],
        ),
      );
      await w.click('r1', 'c');
      await w.type('saw');
      await w.enter();
      expect(w.cell('r1', 'c'), 'Saw');
    });

    testWidgets('a choice: the arrows scroll a long list', (t) async {
      final w = await open(
        t,
        box(
          {'r1': {}},
          fields: [
            {
              'id': 'c',
              'name': 'C',
              'type': 'choice',
              'options': [
                for (var i = 0; i < 200; i++) {'id': 'c$i', 'name': 'Choice $i'},
              ],
            },
          ],
        ),
      );
      await w.click('r1', 'c');
      await w.key(LogicalKeyboardKey.f2);
      for (var i = 0; i <= 40; i++) {
        await w.key(LogicalKeyboardKey.arrowDown);
      }
      final list = t.getRect(find.byKey(collectionChoicesKey));
      expect(list.contains(t.getCenter(find.byKey(const ValueKey('collection-choice-c40')))), isTrue);
      await w.enter();
      expect(w.cell('r1', 'c'), 'Choice 40');
    });

    testWidgets('several choices stays open and ticks each', (t) async {
      final w = await open(t, one(CollectionFieldType.choices));
      await w.click('r1', 'choices');
      await w.type('sa');
      await w.enter();
      expect((w.cell('r1', 'choices'), w.draftText), ('Saw', ''));
      await w.retype('lamp');
      await w.enter();
      expect(w.cell('r1', 'choices'), 'Saw; Lamp');
      await t.tap(find.byKey(const ValueKey('collection-choice-saw')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.cell('r1', 'choices'), 'Lamp');
      await w.enter();
      expect((w.draft, w.active), (null, 'r2.choices'));
    });

    testWidgets('a web address, which opens as http or https only', (t) async {
      final w = await open(t, one(CollectionFieldType.url));
      await w.click('r1', 'url');
      expect(w.enabled(CollectionTool.openLink), isFalse);
      await w.type('javascript:alert(1)');
      await w.enter();
      expect(w.notice, contains('Type a web address'));
      await w.retype('example.com/a');
      await w.enter();
      await w.click('r1', 'url');
      await w.run(CollectionTool.openLink);
      expect(w.opened, ['https://example.com/a']);
      final rect = w.table.window.cellRect(0, 1);
      await w.clickAt(w.place('r1', 'url') + Offset(rect.width / 2 - 8, 0));
      expect(w.opened, hasLength(2));
    });

    testWidgets('an address that isn\'t http or https doesn\'t open', (t) async {
      final w = await open(t, one(CollectionFieldType.url, 'file:///etc/passwd'));
      await w.click('r1', 'url');
      expect(w.enabled(CollectionTool.openLink), isFalse);
      w.state.openLink('r1', 'url');
      expect(w.opened, isEmpty);
    });

    testWidgets('a checkbox whose record is deleted under the pointer turns no other', (t) async {
      final w = await open(t, small);
      final press = await t.startGesture(w.check('r2', 'checkbox'), kind: PointerDeviceKind.mouse);
      w.outsideEdit((c) => c.deleteRecords({'r2'}));
      await t.pump();
      final before = w.saved;
      await press.up();
      await w.settle();
      expect(w.saved, before);
    });

    testWidgets('a page: the app\'s picker sets it with its title, and Open link opens it', (t) async {
      final host = FakeLinkHost();
      final w = await open(
        t,
        one(CollectionFieldType.page),
        pickPage: (context, host) => showDialog(
          context: context,
          builder: (context) => TextButton(
            onPressed: () => Navigator.pop(context, const LinkablePage(pageB, ['Pages', 'Garage'])),
            child: const Text('Pick Garage'),
          ),
        ),
      );
      notedLinkHost = host;
      await w.doubleClick('r1', 'page');
      await t.tap(find.text('Pick Garage'));
      await t.pumpAndSettle();
      expect((w.cell('r1', 'page'), w.draft), ('Garage', null));
      await w.run(CollectionTool.openLink);
      expect(host.opened, [pageB]);
      host.result = NotedLinkResult.pageUnavailable;
      await w.run(CollectionTool.openLink);
      expect(find.text(pageUnavailableNotice), findsOneWidget);
    });

    testWidgets('a page takes a typed address too, with the title of the page', (t) async {
      notedLinkHost = null;
      final w = await open(t, one(CollectionFieldType.page));
      notedLinkHost = FakeLinkHost();
      await w.click('r1', 'page');
      await w.type('noted:page/$pageA');
      await w.enter();
      expect(w.cell('r1', 'page'), 'Home');
    });
  });

  testWidgets('a value that isn\'t read can only be cleared', (t) async {
    final w = await open(t, one(CollectionFieldType.number, {'odd': true}));
    await w.click('r1', 'number');
    await w.key(LogicalKeyboardKey.keyA, character: '5');
    expect(w.draft, isNull);
    expect(w.notice, contains('newer version'));
    await w.key(LogicalKeyboardKey.delete);
    expect(w.saved.record('r1')!.values.containsKey('number'), isFalse);
  });

  group('records', () {
    testWidgets('are added at the end, duplicated and deleted, a step each', (t) async {
      final w = await open(t, small);
      await w.clickAt(t.getCenter(find.byKey(const ValueKey('collection-add-record'))));
      expect((w.order.length, w.selection.row, w.selection.column), (4, 3, 0));
      await w.clickAt(w.rowHeading('r1'));
      await w.run(CollectionTool.duplicateRecords);
      expect(w.cell(w.order[1], 'text'), 'Jigsaw');
      expect(w.selection, const TableSelection.range(1, 0, 1, 3));
      await w.run(CollectionTool.deleteRecords);
      expect(w.order.length, 4);
      for (var i = 0; i < 3; i++) {
        w.c.undo();
      }
      await t.pump();
      expect(w.order, ['r1', 'r2', 'r3']);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('move by a drag of their number and with Alt and the arrows', (t) async {
      final w = await open(t, small);
      await w.drag(w.rowHeading('r1'), w.rowHeading('r3') + const Offset(0, 12));
      expect(w.order, ['r2', 'r3', 'r1']);
      expect(w.editor.activeRecord, 'r1');
      await w.key(LogicalKeyboardKey.arrowUp, alt: true);
      expect(w.order, ['r2', 'r1', 'r3']);
      await w.key(LogicalKeyboardKey.arrowDown, alt: true);
      expect(w.order, ['r2', 'r3', 'r1']);
    });

    testWidgets('don\'t move while the view is sorted, and the tooltip says why', (t) async {
      final w = await open(
        t,
        small.withViews([
          small.views.single.copyWith(sort: const [CollectionSort('text')]),
        ]),
      );
      expect(w.editor.records, ['r2', 'r1', 'r3']);
      await w.click('r1', 'text');
      final command = w.commands[CollectionTool.moveRecordUp.id]!;
      expect(command.enabled, isFalse);
      expect(command.tooltip, contains(sortedMoveNotice));
      expect(find.byTooltip(sortedMoveNotice), findsWidgets);
      await w.key(LogicalKeyboardKey.arrowUp, alt: true);
      expect(w.notice, sortedMoveNotice);
      await w.drag(w.rowHeading('r1'), w.rowHeading('r3') + const Offset(0, 12));
      expect(w.order, ['r1', 'r2', 'r3']);
    });

    testWidgets('that are worked on stay until the selection goes to another', (t) async {
      final w = await open(
        t,
        small.withViews([
          small.views.single.copyWith(
            sort: const [CollectionSort('number')],
            filter: (const CollectionFilter(rules: [CollectionRule('number', 'gt', value: 100)]),),
          ),
        ]),
      );
      expect(w.editor.records, ['r1', 'r2']);
      await w.click('r1', 'number');
      await w.type('5');
      await w.enter();
      // Enter went to the next record, so r1 is gone from the view.
      expect(w.editor.records, ['r2']);
      expect(w.active, 'r2.number');
      await w.type('1');
      await w.key(LogicalKeyboardKey.tab);
      expect(w.editor.records, ['r2'], reason: 'it stays, though 1 isn\'t over 100');
      expect(w.active, 'r2.checkbox');
      await w.run(CollectionTool.addRecord);
      expect((w.editor.records.length, w.selection.column), (1, 0), reason: 'a new record is always visible');
    });
  });

  group('fields', () {
    testWidgets('are added with a name and a type, and a taken name is refused in the dialog', (t) async {
      final w = await open(t, small);
      await w.clickAt(t.getCenter(find.byKey(const ValueKey('collection-add-field'))));
      await t.enterText(find.byKey(collectionNameFieldKey), 'the TEXT');
      await t.tap(find.byKey(const ValueKey('collection-name-done')));
      await t.pump();
      expect(find.text('Another field has that name.'), findsOneWidget);
      await t.enterText(find.byKey(collectionNameFieldKey), 'Bought');
      await t.tap(find.byKey(const ValueKey('collection-type-field')));
      await t.pumpAndSettle();
      await t.tap(find.text('Date').last);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('collection-name-done')));
      await t.pumpAndSettle();
      expect((w.saved.fields.last.name, w.saved.fields.last.type), ('Bought', CollectionFieldType.date));
      expect(w.editor.activeField!.name, 'Bought');
      expect(w.enabled(CollectionTool.addRecord), isTrue, reason: 'the box is still worked in');
    });

    testWidgets('are renamed, moved, hidden and shown from the heading\'s menu', (t) async {
      final w = await open(t, small);
      Future<void> choose(String field, String item) async {
        final edge = w.border(field);
        await w.clickAt(edge - const Offset(11, 0));
        await t.pumpAndSettle();
        await t.tap(find.text(item));
        await t.pumpAndSettle();
      }

      await choose('number', 'Rename field');
      await t.enterText(find.byKey(collectionNameFieldKey), 'Power');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(w.saved.field('number')!.heading, 'Power (W)');
      List<String> shown() => [for (final (field, _) in w.editor.fields) field.id];
      await choose('number', 'Move field left');
      expect(shown(), ['number', 'text', 'checkbox', 'choice']);
      await choose('number', 'Move field right');
      expect(shown(), ['text', 'number', 'checkbox', 'choice']);
      await choose('number', 'Hide field');
      expect(shown(), ['text', 'checkbox', 'choice']);
      await choose('text', 'Show "Power"');
      expect(shown(), contains('number'));
      expect(w.saved.fields.first.id, 'text', reason: 'a view\'s order isn\'t the box\'s');
    });

    testWidgets('are deleted after a question when they have values', (t) async {
      final w = await open(t, small);
      await w.click('r1', 'number');
      await w.run(CollectionTool.deleteField);
      expect(find.text('3 records have a value in it.'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(w.saved.fields, hasLength(4));
      await w.run(CollectionTool.deleteField);
      await t.tap(find.byKey(const ValueKey('collection-delete-field')));
      await t.pumpAndSettle();
      expect(w.saved.field('number'), isNull);
      w.c.undo();
      await t.pump();
      expect(w.cell('r1', 'number'), '650');
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('without values go at once', (t) async {
      final w = await open(t, one(CollectionFieldType.date));
      await w.click('r1', 'date');
      await w.run(CollectionTool.deleteField);
      expect(w.saved.fields, hasLength(1));
      expect(w.enabled(CollectionTool.deleteField), isFalse);
    });

    testWidgets('are sorted by, one step, and the heading shows it', (t) async {
      final w = await open(t, small);
      await w.click('r1', 'number');
      await w.run(CollectionTool.sortDescending);
      expect(w.editor.records, ['r2', 'r1', 'r3']);
      expect(w.commands[CollectionTool.sortDescending.id]!.checked, isTrue);
      expect(find.byIcon(Icons.arrow_downward_rounded), findsWidgets);
      expect(w.active, 'r1.number');
      await w.run(CollectionTool.clearSort);
      expect(w.editor.records, ['r1', 'r2', 'r3']);
      w.c.undo();
      w.c.undo();
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('get their width from a drag of the heading\'s border, as one step', (t) async {
      final w = await open(t, small);
      final from = w.border('number');
      await w.drag(from, from + const Offset(60, 0));
      expect(w.saved.views.single.fieldOf('number')!.width, 180);
      w.c.undo();
      await t.pump();
      expect(w.c.canUndo, isFalse);
      expect(w.table.window.geometry.widthOf(1), 120);
    });
  });

  group('views', () {
    testWidgets('are added, renamed, moved and deleted', (t) async {
      final w = await open(t, small);
      await w.click('r1', 'text');
      await t.tap(find.byKey(const ValueKey('collection-add-view')), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('menu-${CollectionTool.addFormView.id}')), findsOneWidget);
      await t.tap(find.byKey(ValueKey('menu-${CollectionTool.addView.id}')));
      await t.pumpAndSettle();
      List<String> names() => [for (final view in w.saved.views) view.name];
      expect(names(), ['Table', 'Table 2']);
      expect(w.editor.view!.name, 'Table 2');
      await w.run(CollectionTool.renameView);
      await t.enterText(find.byKey(collectionNameFieldKey), 'Heavy');
      await t.tap(find.byKey(const ValueKey('collection-name-done')));
      await t.pumpAndSettle();
      await w.run(CollectionTool.moveViewLeft);
      expect(names(), ['Heavy', 'Table']);
      await w.key(LogicalKeyboardKey.pageDown, ctrl: true);
      expect(w.editor.view!.name, 'Table');
      await w.run(CollectionTool.deleteView);
      expect(names(), ['Heavy']);
      expect(w.editor.view!.name, 'Heavy');
      expect(w.enabled(CollectionTool.deleteView), isFalse);
    });

    testWidgets('keep the shown one for the session', (t) async {
      final w = await open(t, changed(on(small).addView('Other', CollectionViewKind.table)).data);
      final other = w.saved.views.last.id;
      await t.tap(find.byKey(ValueKey('collection-view-$other')), kind: PointerDeviceKind.mouse);
      await w.settle();
      await t.pumpWidget(const SizedBox());
      await w.pump();
      expect(w.editor.view!.id, other);
    });
  });

  testWidgets('the search is without case, in all fields, and the count says how many', (t) async {
    final w = await open(t, small);
    final count = find.byKey(const ValueKey('collection-count'));
    expect(t.widget<Text>(count).data, '3 records');
    await t.enterText(find.byKey(collectionSearchKey), 'DRI');
    await t.pump(const Duration(milliseconds: 200));
    expect(w.editor.records, ['r2']);
    expect(t.widget<Text>(count).data, '1 of 3');
    await t.enterText(find.byKey(collectionSearchKey), 'nothing');
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('No records match.'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('collection-clear-search')), kind: PointerDeviceKind.mouse);
    await w.settle();
    expect(w.editor.records, hasLength(3));
    expect((w.c.canUndo, w.c.hasOpenEditorCommits), (false, false));
  });

  group('the clipboard', () {
    testWidgets('copies shown values with the guard, and a paste gives them back', (t) async {
      final w = await open(t, one(CollectionFieldType.number, 5));
      await w.click('r1', 'text');
      await w.type('=1+1');
      await w.enter();
      await w.clickAt(w.rowHeading('r1'));
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      expect(w.clipboard, "'=1+1\t5\r\n");
      await w.click('r2', 'text');
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await w.settle();
      expect((w.cell('r2', 'text'), w.cell('r2', 'number')), ('=1+1', '5'));
      expect(w.selection, const TableSelection.range(1, 0, 1, 1));
    });

    testWidgets('pastes over the shown records and adds the rest as new ones, one step', (t) async {
      final w = await open(t, small);
      await w.click('r3', 'text');
      w.clipboard = 'Torch\t9\r\nVice\tabout 12\r\n"two\r\nlines"\t7\r\n';
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await w.settle();
      expect(w.order, hasLength(5));
      expect((w.cell('r3', 'text'), w.cell('r3', 'number')), ('Torch', '9'));
      expect(w.cell(w.order[4], 'text'), 'two\r\nlines');
      expect(w.cell(w.order[3], 'number'), 'about 12');
      expect(w.notice, "1 value doesn't fit its field. It is kept as text.");
      w.c.undo();
      await t.pump();
      expect((w.saved, w.c.canUndo), (small, false));
    });

    testWidgets('what a paste says goes with its undo, and with no other change', (t) async {
      final w = await open(t, small);
      const kept = "1 value doesn't fit its field. It is kept as text.";
      Future<void> paste() async {
        await w.click('r3', 'text');
        w.clipboard = 'Torch\tabout 12';
        await w.key(LogicalKeyboardKey.keyV, ctrl: true);
        await w.settle();
        expect((w.cell('r3', 'number'), w.notice), ('about 12', kept));
      }

      await paste();
      await w.key(LogicalKeyboardKey.keyZ, ctrl: true);
      await w.settle();
      expect((w.saved, w.notice), (small, null));

      await paste();
      w.outsideEdit((c) => c.setCell('r1', 'text', const TextCell('theirs')));
      await w.settle();
      expect((w.cell('r3', 'number'), w.notice), ('about 12', kept));

      // A notice about something else stays.
      await w.click('r1', 'text');
      await w.type('Mine');
      await w.enter();
      w.editor.say('Something else.');
      w.c.undo();
      await w.settle();
      expect((w.cell('r1', 'text'), w.notice), ('theirs', 'Something else.'));
    });

    testWidgets('says which choices a paste adds, with what it keeps as text', (t) async {
      final two = changed(on(small).addField('State', CollectionFieldType.choices)).data;
      final w = await open(t, two);
      Future<void> paste(String field, String text) async {
        await w.click('r1', field);
        w.clipboard = text;
        await w.key(LogicalKeyboardKey.keyV, ctrl: true);
        await w.settle();
      }

      await paste('choice', 'Plane\r\nSaw\r\nplane');
      expect(w.notice, 'Added 1 choice to The choice.');
      expect(find.text(w.notice!), findsOneWidget);
      await paste('choice', 'Rasp\r\nFile');
      expect(w.notice, 'Added 2 choices to The choice.');
      await paste('number', 'about 12\tyes\tHammer\tnew; old');
      expect(w.notice, "Added 3 choices to 2 fields. 1 value doesn't fit its field. It is kept as text.");
      w.c.undo();
      await w.settle();
      expect(w.notice, isNull);
      await paste('choice', 'Lamp');
      expect(w.notice, isNull, reason: 'it was there');
    });

    testWidgets('what a new box says of its pasted rows goes with them', (t) async {
      final w = await open(t, codec.create());
      w.clipboard = 'Tool\tPower\r\nJigsaw\t650\r\n\t\r\nDrill\t800\r\n';
      await t.tap(find.byKey(const ValueKey('collection-start-paste')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.notice, '1 blank row was left out.');
      w.c.undo();
      await w.settle();
      expect((w.saved.fields.length, w.notice), (0, null));
    });

    testWidgets('asks about more columns than fields: add them, leave them out, or nothing', (t) async {
      final w = await open(t, small);
      Future<void> paste(Finder answer) async {
        await w.click('r1', 'choice');
        w.clipboard = 'Saw\textra\tmore\r\n';
        await w.key(LogicalKeyboardKey.keyV, ctrl: true);
        await t.pumpAndSettle();
        await t.tap(answer);
        await t.pumpAndSettle();
      }

      await paste(find.text('Cancel'));
      expect((w.saved, w.c.canUndo), (small, false));
      await paste(find.byKey(const ValueKey('collection-leave-out')));
      expect(w.saved.fields, hasLength(4));
      await paste(find.byKey(const ValueKey('collection-add-columns')));
      expect(w.saved.fields, hasLength(6));
      expect(textAt(w.saved, 'r1', w.saved.fields.last.id), 'more');
    });

    testWidgets('cut takes what it copied and leaves a value that isn\'t read; Delete takes that too', (t) async {
      final w = await open(t, one(CollectionFieldType.number, {'odd': true}));
      await w.clickAt(w.rowHeading('r1'));
      await w.key(LogicalKeyboardKey.keyX, ctrl: true);
      expect(w.clipboard, 'First\t\r\n');
      expect((w.cell('r1', 'text'), w.cell('r1', 'number')), ('', '?'));
      await w.key(LogicalKeyboardKey.delete);
      expect(w.cell('r1', 'number'), '');
    });

    testWidgets('a cut the clipboard refuses clears nothing, and says so', (t) async {
      final w = await open(t, one(CollectionFieldType.number, 5));
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') throw PlatformException(code: 'busy');
        return null;
      });
      await w.clickAt(w.rowHeading('r1'));
      await w.key(LogicalKeyboardKey.keyX, ctrl: true);
      await w.settle();
      expect((w.cell('r1', 'text'), w.cell('r1', 'number')), ('First', '5'));
      expect(w.notice, 'The clipboard didn\'t take the text. Try again.');
    });

    testWidgets('a cut of more than a paste takes clears nothing and says so; a copy has it', (t) async {
      // The copied row is 9 characters.
      for (final (bytes, isCut) in [(8, false), (9, true)]) {
        final data = one(CollectionFieldType.number, 5);
        final w = CollectionWorld(t, data, limits: CollectionLimits(encodedBytes: bytes));
        await w.pump();
        await w.clickAt(w.rowHeading('r1'));
        await w.key(LogicalKeyboardKey.keyX, ctrl: true);
        await w.settle();
        expect(
          (w.cell('r1', 'text'), w.clipboard, w.notice),
          isCut ? ('', 'First\t5\r\n', null) : ('First', null, 'That is too much to cut at once. Select less.'),
        );
        if (isCut) continue;
        await w.key(LogicalKeyboardKey.keyC, ctrl: true);
        await w.settle();
        expect((w.clipboard, w.saved), ('First\t5\r\n', data));
      }
    });

    testWidgets('a cut of cells that changed while the clipboard took them only copies', (t) async {
      final w = await open(t, one(CollectionFieldType.number, 5));
      final answer = Completer<void>();
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') await answer.future;
        return null;
      });
      await w.clickAt(w.rowHeading('r1'));
      await w.key(LogicalKeyboardKey.keyX, ctrl: true);
      expect(w.cell('r1', 'number'), '5', reason: 'nothing goes before the clipboard has it');
      w.outsideEdit((c) => c.commitText('r1', 'number', '7'));
      await t.pump();
      answer.complete();
      await w.settle();
      expect((w.cell('r1', 'text'), w.cell('r1', 'number')), ('First', '7'));
    });

    testWidgets('refuses a text no box holds before it parses it, in a new box too', (t) async {
      for (final data in [small, codec.create()]) {
        final w = CollectionWorld(t, data, limits: const CollectionLimits(encodedBytes: 1024 * 1024));
        await w.pump();
        // Blanks only: parsed, they are no data and pass every cap.
        w.clipboard = 'Name${'\t' * 1024 * 1024}';
        if (data.fields.isEmpty) {
          await t.tap(find.byKey(const ValueKey('collection-start-paste')), kind: PointerDeviceKind.mouse);
        } else {
          await w.click('r1', 'text');
          await w.key(LogicalKeyboardKey.keyV, ctrl: true);
        }
        await w.settle();
        expect(w.notice, 'A Collection box holds 1 MB of data.');
        expect((w.saved, w.c.canUndo), (data, false));
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('gives a pasted page address its title', (t) async {
      final w = await open(t, one(CollectionFieldType.page));
      notedLinkHost = FakeLinkHost();
      await w.click('r1', 'page');
      w.clipboard = 'noted:page/$pageB';
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await w.settle();
      expect(w.cell('r1', 'page'), 'Garage');
    });
  });
}
