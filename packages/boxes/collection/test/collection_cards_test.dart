// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The cards: what one shows, their groups, the keyboard, the mouse, touch and a
// screen reader, and that only those that can be seen are built.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/model/collection_cell.dart' show cellReads;
import 'package:noted_box_collection/src/ui/card_geometry.dart';
import 'package:noted_box_collection/src/ui/record_form.dart' show recordFormKey;
import 'package:noted_box_collection/src/ui/table_selection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// Seven records: three saws, two drills, one without a kind and one whose kind
/// doesn't fit.
CollectionData _cards({Map<String, Object?> view = const {'group': 'choice'}}) => box({
  'r1': {'text': 'Jigsaw', 'number': 650, 'choice': 'saw', 'checkbox': true},
  'r2': {'text': 'Hammer drill', 'number': 800, 'choice': 'drill'},
  'r3': {'text': 'Band saw', 'choice': 'saw', 'longText': 'one\ntwo'},
  'r4': {'text': 'Clamp', 'date': '2026-01-02'},
  'r5': {'number': 12, 'choice': 'saw'},
  'r6': {'text': 'Drill press', 'choice': 'drill'},
  'r7': {
    'text': 'Mystery',
    'choice': {'text': 'odd'},
  },
}, view: {'name': 'Cards', 'kind': 'cards', ...view});

Finder _key(String id) => find.byKey(ValueKey('collection-$id'));
Finder _card(String record) => _key('card-$record');

List<String> _texts(WidgetTester t, Finder of) => [
  for (final text in t.widgetList<Text>(find.descendant(of: of, matching: find.byType(Text)))) text.data!,
];

void main() {
  Future<CollectionWorld> open(
    WidgetTester t, {
    CollectionData? data,
    Size size = const Size(660, 700),
    bool touch = false,
    bool readOnly = false,
    double text = 1,
  }) async {
    final w = CollectionWorld(t, data ?? _cards(), size: size);
    w.c.readOnly = readOnly;
    await w.pump(touch: touch, text: text);
    expect(find.byKey(recordCardsKey), findsOneWidget);
    return w;
  }

  /// The box is worked in, with the card of [record] selected.
  Future<void> select(CollectionWorld w, String record) async {
    await w.clickAt(w.t.getCenter(_card(record)), buttons: kSecondaryButton);
    await w.t.sendKeyEvent(LogicalKeyboardKey.escape);
    await w.t.pumpAndSettle();
    expect(w.editor.activeRecord, record);
  }

  group('a card', () {
    testWidgets('has the name, then the next fields of the view that have a value', (t) async {
      await open(t, data: _cards(view: const {}));
      expect(_texts(t, _card('r1')), [
        'Jigsaw', 'The number (W)', '650', 'The checkbox', 'The choice', 'Saw', //
      ]);
      expect(_texts(t, _card('r3')), ['Band saw', 'The longText', 'one two', 'The choice', 'Saw']);
      expect(_texts(t, _card('r5')).first, 'No name');
      expect(_texts(t, _card('r7')), ['Mystery', 'The choice', 'odd']);
    });

    testWidgets('follows the order and the hidden fields of the view, four fields at most', (t) async {
      final record = {
        'text': 'a', 'longText': 'b', 'number': 1, 'date': '2026-01-01', 'choice': 'saw', 'url': 'c.example', //
      };
      final w = await open(
        t,
        data: box({'r1': record}, view: {
          'kind': 'cards',
          'fields': [
            {'id': 'url'},
            {'id': 'text'},
            {'id': 'date', 'hidden': true},
          ],
        }),
      );
      expect(_texts(t, _card('r1')), [
        'a', 'The url', 'c.example', 'The longText', 'b', 'The number (W)', '1', 'The choice', 'Saw', //
      ]);
      w.outsideEdit((c) => c.setHidden('v', 'text', hidden: true));
      await t.pump();
      expect(_texts(t, _card('r1')).first, 'c.example', reason: 'the view hides the name');
    });

    testWidgets('fits the width with as many as go beside each other', (t) async {
      for (final (width, columns) in [(220.0, 1), (440.0, 2), (660.0, 3), (1100.0, 5)]) {
        final w = await open(t, size: Size(width, 700));
        expect(w.cards.geometry.columns, columns, reason: '$width');
        final last = t.getRect(_card(w.editor.records[columns < 3 ? columns - 1 : 2]));
        final box = t.getRect(find.byKey(recordCardsKey));
        if (columns <= 3) expect(last.right, closeTo(box.right - collectionCardGap, 1.5));
        await t.pumpWidget(const SizedBox());
      }
    });
  });

  group('groups', () {
    testWidgets('have headings in the field\'s order with their counts, "No value" last', (t) async {
      final w = await open(t);
      expect([for (final id in ['saw', 'drill', '']) _texts(t, _key('group-$id'))], [
        ['Saw', '3'],
        ['Drill', '2'],
        ['No value', '2'],
      ]);
      expect(_key('group-lamp'), findsNothing, reason: 'no record has it');
      expect(w.editor.records, ['r1', 'r3', 'r5', 'r2', 'r6', 'r4', 'r7']);
      expect(_texts(t, _card('r1')), isNot(contains('Saw')), reason: 'the heading says it');
      expect(_texts(t, _card('r7')), contains('odd'), reason: 'a text that is no choice isn\'t hidden');
      expect(t.getTopLeft(_key('group-saw')).dy, lessThan(t.getTopLeft(_card('r1')).dy));
      expect(t.getTopLeft(_key('group-drill')).dy, greaterThan(t.getBottomLeft(_card('r5')).dy));
    });

    testWidgets('are set from the header and by the command, one step, for this view only', (t) async {
      final w = await open(t, data: _cards(view: const {}));
      await t.tap(_key('group'), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('collection-group-by-')), findsOneWidget);
      expect(find.text('By The choices'), findsNothing, reason: 'a record can have several');
      await t.tap(find.text('By The choice'));
      await t.pumpAndSettle();
      expect((find.byType(Dialog).evaluate().length, w.saved.view('v')!.group), (0, 'choice'));
      expect(_key('group-saw'), findsOneWidget);
      expect(w.commands[CollectionTool.group.id]!.checked, isTrue);
      expect(find.byTooltip('Group cards: by The choice'), findsOneWidget);
      w.c.undo();
      await w.settle();
      expect((_key('group-saw').evaluate().length, w.c.canUndo), (0, false));
      w.c.redo();
      await w.settle();
      await w.run(CollectionTool.group);
      await t.tap(find.text('No groups'));
      await t.pumpAndSettle();
      expect(w.saved.view('v')!.group, isNull);
      await w.run(CollectionTool.addView);
      expect(w.enabled(CollectionTool.group), isFalse);
      expect(w.commands[CollectionTool.group.id]!.tooltip, contains('Only a view of cards has groups.'));
      expect(_key('group'), findsNothing);
    });

    testWidgets('the dialog stays with what is there, and says when its view went', (t) async {
      final two = changed(on(_cards(view: const {})).addView('Other', CollectionViewKind.table)).data;
      final w = await open(t, data: two);
      await t.tap(_key('group'), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      w.outsideEdit((c) => c.deleteField('choice'));
      await t.pumpAndSettle();
      expect(find.text('By The choice'), findsNothing);
      expect(find.text('A field of the type Choice groups cards. There is none.'), findsOneWidget);
      w.outsideEdit((c) => c.deleteView('v'));
      await t.pumpAndSettle();
      expect(find.text('This view was deleted, so nothing was changed.'), findsOneWidget);
      expect(find.text('No groups'), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('a field picked before its change shows does nothing, and says so', (t) async {
      final w = await open(t, data: _cards(view: const {}));
      await t.tap(_key('group'), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      w.outsideEdit((c) => c.deleteField('choice'));
      final before = w.saved;
      await t.tap(find.text('By The choice'));
      await t.pumpAndSettle();
      expect(w.saved, before);
      expect(find.text('The collection changed. Try again.'), findsOneWidget);
    });

    testWidgets('go when the field is deleted or gets another type', (t) async {
      final w = await open(t);
      w.outsideEdit((c) => c.changeType(c.typeChange('choice', CollectionFieldType.text)!));
      await t.pump();
      expect((w.editor.groups, find.text('No value').evaluate().length), (null, 0));
      expect(w.editor.records, ['r1', 'r2', 'r3', 'r4', 'r5', 'r6', 'r7']);
    });
  });

  group('the keyboard', () {
    testWidgets('goes by place, over the groups', (t) async {
      final w = await open(t, size: const Size(440, 900));
      // Two beside each other: r1 r3 | r5 || r2 r6 || r4 r7.
      await select(w, 'r1');
      Future<String?> after(LogicalKeyboardKey key, {bool ctrl = false}) async {
        await w.key(key, ctrl: ctrl);
        return w.editor.activeRecord;
      }

      expect(await after(LogicalKeyboardKey.arrowRight), 'r3');
      expect(await after(LogicalKeyboardKey.arrowDown), 'r5', reason: 'the last of a shorter line');
      expect(await after(LogicalKeyboardKey.arrowDown), 'r2');
      expect(await after(LogicalKeyboardKey.arrowRight), 'r6');
      expect(await after(LogicalKeyboardKey.arrowDown), 'r7');
      expect(await after(LogicalKeyboardKey.arrowDown), 'r7');
      expect(await after(LogicalKeyboardKey.arrowUp), 'r6');
      expect(await after(LogicalKeyboardKey.arrowLeft), 'r2');
      expect(await after(LogicalKeyboardKey.arrowLeft), 'r5');
      expect(await after(LogicalKeyboardKey.end), 'r7');
      expect(await after(LogicalKeyboardKey.home), 'r1');
      expect(await after(LogicalKeyboardKey.arrowUp), 'r1');
      expect(await after(LogicalKeyboardKey.tab), 'r3');
      expect(await after(LogicalKeyboardKey.pageDown), 'r7');
      expect(await after(LogicalKeyboardKey.pageUp), 'r3', reason: 'at the same place across');
    });

    testWidgets('Enter opens the record, Escape goes back to its card, and next is the next card', (t) async {
      final w = await open(t);
      await select(w, 'r3');
      await w.enter();
      expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r3'));
      expect(find.byKey(recordFormKey), findsOneWidget);
      await w.key(LogicalKeyboardKey.pageDown);
      expect(w.active, 'r5.text');
      await w.key(LogicalKeyboardKey.pageDown);
      expect(w.active, 'r2.text', reason: 'the order of the cards');
      await w.key(LogicalKeyboardKey.escape);
      expect((w.editor.isCards, w.editor.activeRecord), (true, 'r2'));
      await w.key(LogicalKeyboardKey.arrowRight);
      expect(w.editor.activeRecord, 'r6', reason: 'the cards have the keyboard');
      for (final key in [LogicalKeyboardKey.f2, LogicalKeyboardKey.space]) {
        await w.key(key, character: key == LogicalKeyboardKey.space ? ' ' : null);
        expect(w.editor.isRecordOpen, isTrue);
        await w.key(LogicalKeyboardKey.escape);
      }
    });

    testWidgets('Delete takes the record, and typing changes nothing', (t) async {
      final w = await open(t);
      await select(w, 'r3');
      final before = w.saved;
      await w.key(LogicalKeyboardKey.keyA, character: 'a');
      await w.key(LogicalKeyboardKey.backspace);
      expect((w.saved, w.draft), (before, null));
      await w.key(LogicalKeyboardKey.delete);
      expect((w.order.contains('r3'), w.order.length), (false, 6));
      expect(w.editor.activeRecord, 'r5', reason: 'the next card');
      w.c.undo();
      await w.settle();
      expect((w.saved, w.c.canUndo), (before, false));
    });

    testWidgets('a copy has all shown fields; the tools of cells and fields are off', (t) async {
      final w = await open(t);
      await select(w, 'r1');
      await w.key(LogicalKeyboardKey.keyC, ctrl: true);
      expect(w.clipboard, 'Jigsaw\t\t650\t\tYes\tSaw\t\t\t\r\n');
      for (final tool in [
        CollectionTool.cut,
        CollectionTool.paste,
        CollectionTool.clearCells,
        CollectionTool.renameField,
        CollectionTool.fieldSettings,
        CollectionTool.deleteField,
        CollectionTool.moveFieldLeft,
        CollectionTool.moveFieldRight,
        CollectionTool.hideField,
        CollectionTool.sortAscending,
        CollectionTool.sortDescending,
        CollectionTool.openLink,
      ]) {
        expect(w.enabled(tool), isFalse, reason: tool.label);
      }
      expect(w.commands[CollectionTool.cut.id]!.tooltip, contains('A card has no cells.'));
    });

    testWidgets('Alt and the arrows move a card within its group', (t) async {
      final w = await open(t);
      await select(w, 'r3');
      await w.key(LogicalKeyboardKey.arrowUp, alt: true);
      expect(w.editor.records.take(3), ['r3', 'r1', 'r5']);
      expect(w.editor.activeRecord, 'r3');
      expect(w.enabled(CollectionTool.moveRecordUp), isFalse);
      final before = w.saved;
      await w.key(LogicalKeyboardKey.end);
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect((w.editor.activeRecord, w.enabled(CollectionTool.moveRecordUp)), ('r4', false));
      await w.key(LogicalKeyboardKey.arrowUp, alt: true);
      expect(w.saved, before);
    });
  });

  group('a pointer', () {
    testWidgets('a click opens the record, a right click selects the card for the menu', (t) async {
      final w = await open(t);
      await w.clickAt(t.getCenter(_card('r2')));
      expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r2'));
      await t.tap(_key('close-record'), kind: PointerDeviceKind.mouse);
      await w.settle();
      await w.clickAt(t.getCenter(_card('r4')), buttons: kSecondaryButton);
      expect((w.editor.isCards, w.editor.activeRecord), (true, 'r4'));
      expect(find.byKey(const ValueKey('context-menu')), findsOneWidget);
    });

    testWidgets('a finger opens a card and scrolls them', (t) async {
      final w = await open(t, touch: true, size: const Size(330, 420));
      expect(t.getSize(_key('add-record').hitTestable().evaluate().isEmpty ? _card('r1') : _key('add-record')).height, greaterThanOrEqualTo(44));
      await t.tap(_card('r1'));
      await w.settle();
      expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r1'));
      await t.tap(_key('close-record'));
      await w.settle();
      final before = t.getTopLeft(_card('r1')).dy;
      await t.drag(_card('r1'), const Offset(0, -60));
      await t.pump();
      expect(t.getTopLeft(_card('r1')).dy, lessThan(before));
      expect(w.editor.isRecordOpen, isFalse);
    });

    testWidgets('a deleted card under the pointer opens no other', (t) async {
      final w = await open(t);
      final press = await t.startGesture(t.getCenter(_card('r3')), kind: PointerDeviceKind.mouse);
      await t.pump();
      w.outsideEdit((c) => c.deleteRecords({'r3'}));
      await t.pump();
      await press.up();
      await w.settle();
      expect((w.editor.isRecordOpen, w.draft), (false, null));
    });
  });

  testWidgets('a new record is the last card, selected, in one step', (t) async {
    final w = await open(t);
    await t.tap(_key('add-record'), kind: PointerDeviceKind.mouse);
    await w.settle();
    expect(w.order, hasLength(8));
    expect((w.editor.records.last, w.editor.activeRecord, w.editor.isCards), (w.order.last, w.order.last, true));
    expect(_card(w.order.last).hitTestable(), findsOneWidget);
    w.c.undo();
    await w.settle();
    expect((w.order.length, w.c.canUndo), (7, false));
  });

  testWidgets('filter, sort and search work as in the table, and a changed card stays until the next', (t) async {
    final data = changed(
      on(_cards(view: const {})).setFilter('v', const CollectionFilter(rules: [CollectionRule('number', 'gt', value: 100)])),
    ).data;
    final w = await open(t, data: changed(on(data).setSort('v', const [CollectionSort('number')])).data);
    expect(w.editor.records, ['r1', 'r2']);
    await select(w, 'r1');
    await w.enter();
    await w.key(LogicalKeyboardKey.arrowDown);
    await w.key(LogicalKeyboardKey.arrowDown);
    await w.type('5');
    await w.enter();
    await w.key(LogicalKeyboardKey.escape);
    expect(w.cell('r1', 'number'), '5');
    expect(w.editor.records, ['r1', 'r2']);
    await w.key(LogicalKeyboardKey.arrowRight);
    expect(w.editor.records, ['r2']);
    w.editor.setSearch('nothing');
    await t.pump();
    expect(find.text('No records match.'), findsOneWidget);
    expect(w.editor.records, isEmpty);
  });

  testWidgets('a sorted card stays beside its neighbour in its group', (t) async {
    final sorted = changed(on(_cards()).setSort('v', const [CollectionSort('text')])).data;
    final w = await open(t, data: sorted);
    // Band saw, Jigsaw, then the one without a name.
    expect(w.editor.records.take(3).toList(), ['r3', 'r1', 'r5']);
    await select(w, 'r1');
    await w.enter();
    await w.type('Aaa');
    await w.enter();
    await w.key(LogicalKeyboardKey.escape);
    expect(w.editor.records.take(3).toList(), ['r3', 'r1', 'r5']);
    await w.key(LogicalKeyboardKey.arrowRight);
    expect(w.editor.records.take(3).toList(), ['r1', 'r3', 'r5']);
  });

  group('a draft', () {
    /// The record r2 is open over the cards with a draft of 999 on its number,
    /// which another device then sets to 5.
    Future<CollectionWorld> drafting(WidgetTester t) async {
      final w = await open(t);
      await w.clickAt(t.getCenter(_card('r2')));
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.type('999');
      expect(w.draft, isNotNull);
      return w;
    }

    final acts = <String, Future<void> Function(CollectionWorld w)>{
      'Back to the cards': (w) => w.clickAt(w.t.getCenter(_key('close-record'))),
      'the command Delete records': (w) => w.run(CollectionTool.deleteRecords),
      'the command Group cards': (w) => w.run(CollectionTool.group),
      'the header\'s group button': (w) => w.clickAt(w.t.getCenter(_key('group'))),
      'the command Add cards view': (w) => w.run(CollectionTool.addCardsView),
    };
    for (final MapEntry(key: what, value: act) in acts.entries) {
      testWidgets('that goes to a recovered record stops $what', (t) async {
        final w = await drafting(t);
        w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
        await t.pump();
        final before = w.saved;
        await act(w);
        await t.pumpAndSettle();
        expect(w.order, hasLength(8));
        expect(w.saved.withRecords(w.saved.records.sublist(0, 7)), before);
        expect((w.cell(w.order.last, 'number'), w.editor.activeRecord), ('999', w.order.last));
        expect((w.draft, w.notice), (null, collectionRecoveredNotice));
        expect(find.byType(Dialog), findsNothing);
      });
    }

    testWidgets('whose view is deleted elsewhere has the form over the cards, not nothing', (t) async {
      final data = changed(on(_cards()).addView('Table', CollectionViewKind.table)).data;
      final w = CollectionWorld(t, data);
      w.module.showsView(w.id, data.views.last.id);
      await w.pump();
      await w.click('r2', 'number');
      await w.type('x');
      w.outsideEdit((c) => c.deleteView(data.views.last.id));
      await w.settle();
      expect((w.editor.view!.kind, w.draft != null), (CollectionViewKind.cards, true));
      expect((find.byKey(collectionCellEditorKey).evaluate().length, w.draftText), (1, 'x'));
      await w.retype('7');
      await w.key(LogicalKeyboardKey.enter);
      await w.settle();
      expect((w.draft, w.cell('r2', 'number'), w.editor.isCards), (null, '7', true));
      expect(find.byKey(recordCardsKey), findsOneWidget);
    });
  });

  group('10,000 records', () {
    CollectionData many({bool grouped = true}) => box({
      for (var i = 0; i < 10000; i++)
        'r$i': {'text': 'Item $i', 'number': i, 'choice': const ['saw', 'drill', 'lamp'][i % 3]},
    }, view: {'kind': 'cards', if (grouped) 'group': 'choice'});

    testWidgets('only the cards that show are built, at the start and at the end', (t) async {
      final data = many();
      RecordCardsState.built = 0;
      final w = CollectionWorld(t, data, size: const Size(660, 420));
      await w.pump();
      final frames = RecordCardsState.built;
      // Three columns, and at most five lines in that height.
      expect(find.byType(InkWell).evaluate().where((e) => '${e.widget.key}'.contains('collection-card-')).length, lessThanOrEqualTo(15));
      expect(frames, lessThanOrEqualTo(3 * 15));
      await w.clickAt(t.getCenter(_card('r0')), buttons: kSecondaryButton);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      RecordCardsState.built = 0;
      cellReads = 0;
      final queries = CollectionEditor.queries;
      await w.key(LogicalKeyboardKey.end);
      expect(w.editor.activeRecord, 'r9998');
      expect(_card('r9998').hitTestable(), findsOneWidget);
      expect(RecordCardsState.built, lessThanOrEqualTo(3 * 15));
      expect(cellReads, lessThan(400));
      expect(CollectionEditor.queries, queries);
      await w.key(LogicalKeyboardKey.home);
      expect(_card('r0').hitTestable(), findsOneWidget);
      expect(find.text('Saw').hitTestable(), findsOneWidget, reason: 'the first line shows its heading');
    });

    testWidgets('the place is kept for each view and while a record is open', (t) async {
      final data = changed(on(many(grouped: false)).addView('Other', CollectionViewKind.cards)).data;
      final w = CollectionWorld(t, data, size: const Size(660, 420));
      await w.pump();
      double place() => t.state<ScrollableState>(find.descendant(
        of: find.byKey(recordCardsKey),
        matching: find.byType(Scrollable),
      ).first).position.pixels;
      Future<void> tab(String view) async {
        await t.tap(find.text(view), kind: PointerDeviceKind.mouse);
        await w.settle();
      }

      await w.wheel(t.getCenter(_card('r0')), const Offset(0, 4000));
      await w.settle();
      expect((_card('r0').evaluate().length, place()), (0, 4000));
      // The selected card is brought into view, so it is one that shows.
      final card = find.byWidgetPredicate(
        (widget) => widget.key is ValueKey<String> && (widget.key! as ValueKey<String>).value.startsWith('collection-card-'),
      );
      final shown = t.widget(card.hitTestable().first).key! as ValueKey<String>;
      expect(w.editor.select(TableSelection(w.editor.rowOf(shown.value.split('-').last), 0), show: false), isTrue);
      await w.settle();
      expect(place(), 4000);
      await tab('Other');
      await w.wheel(t.getCenter(find.byKey(recordCardsKey)), Offset(0, -place()));
      await w.settle();
      expect((_card('r0').hitTestable().evaluate().length, place()), (1, 0));
      await tab('Table');
      expect(place(), 4000);

      await w.clickAt(t.getCenter(find.byKey(shown)));
      expect(w.editor.isRecordOpen, isTrue);
      await w.key(LogicalKeyboardKey.escape);
      await w.settle();
      expect((w.editor.isRecordOpen, place()), (false, 4000));
    });
  });

  testWidgets('a screen reader hears the headings and the cards, and opens one', (t) async {
    final handle = t.ensureSemantics();
    final w = await open(t);
    expect(find.semantics.byLabel('Saw, 3 records'), findsOne);
    expect(find.semantics.byLabel('No value, 2 records'), findsOne);
    expect(find.semantics.byLabel('No name, record 3, The number (W) 12'), findsOne);
    t.semantics.performAction(find.semantics.byLabel(RegExp('^Hammer drill, record 4')), SemanticsAction.tap);
    await w.settle();
    expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r2'));
    handle.dispose();
  });

  testWidgets('read-only: a click opens the record, and nothing adds or groups', (t) async {
    final w = await open(t, readOnly: true);
    expect((_key('add-record').evaluate().length, _key('group').evaluate().length), (0, 0));
    await w.clickAt(t.getCenter(_card('r4')));
    expect((w.editor.isRecordOpen, w.editor.activeRecord), (true, 'r4'));
    await t.tap(_key('close-record'), kind: PointerDeviceKind.mouse);
    await w.settle();
    expect(find.byKey(recordCardsKey), findsOneWidget);
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('nothing overflows with text at 200 % and on a phone', (t) async {
    for (final size in const [Size(330, 420), Size(660, 700)]) {
      final w = await open(t, text: 2, touch: true, size: size);
      expect(t.takeException(), isNull);
      await w.run(CollectionTool.group);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    }
  });

  testWidgets('cards are added from the header, and a template\'s box fits them', (t) async {
    final w = CollectionWorld(t, small);
    await w.pump();
    await w.click('r1', 'text');
    await t.tap(_key('add-view'), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await t.tap(find.text('Cards'));
    await t.pumpAndSettle();
    expect((w.saved.views.last.name, w.saved.views.last.kind), ('Cards', CollectionViewKind.cards));
    expect(find.byKey(recordCardsKey), findsOneWidget);
    final size = CollectionModule().templateSize(_cards(), newCollectionBoxSize)!;
    expect(size.width, 632);
    expect(size.height, inInclusiveRange(400, 640));
  });
}
