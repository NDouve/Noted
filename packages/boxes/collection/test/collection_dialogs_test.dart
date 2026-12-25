// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The dialogs of a view (filter, sort, fields) and of a field (its settings and
// its type), and that one that was open while the page changed writes to its
// own box or not at all.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/model/collection_cell.dart' show cellReads;
import 'package:noted_box_collection/src/ui/table_selection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

Finder _key(String id) => find.byKey(ValueKey('collection-$id'));

/// Three records with a value of every type.
final CollectionData _all = box({
  'r1': {
    'text': 'Jigsaw',
    'longText': 'one',
    'number': 650,
    'date': '2026-12-26',
    'checkbox': true,
    'choice': 'saw',
    'choices': ['saw'],
  },
  'r2': {
    'text': 'Drill',
    'number': 800,
    'date': '2026-12-01',
    'choice': 'drill',
    'choices': ['saw', 'drill'],
  },
  'r3': {'text': 'Lamp', 'number': 12, 'choice': 'lamp'},
});

extension on WidgetTester {
  Future<void> hit(String id) async {
    await ensureVisible(_key(id));
    await tap(_key(id), kind: PointerDeviceKind.mouse);
    await pumpAndSettle();
  }

  /// Picks [label] in the list [id].
  Future<void> pick(String id, String label) async {
    await hit(id);
    await tap(find.text(label).last);
    await pumpAndSettle();
  }

  Future<void> fill(String id, String text) async {
    await enterText(_key(id), text);
    await pump(const Duration(milliseconds: 200));
  }

  String? get problem {
    final note = find.descendant(of: _key('dialog-problem'), matching: find.byType(Text));
    return note.evaluate().isEmpty ? null : widget<Text>(note).data;
  }

  String get matching => widget<Text>(_key('matching')).data!;
}

void main() {
  Future<CollectionWorld> open(
    WidgetTester t,
    CollectionTool tool, {
    CollectionData? data,
    CollectionLimits limits = const CollectionLimits(),
    String field = 'text',
    bool touch = false,
  }) async {
    final w = CollectionWorld(t, data ?? _all, limits: limits);
    await w.pump(touch: touch);
    await w.clickAt(w.heading(field));
    await w.run(tool);
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    return w;
  }

  CollectionFilter? filterOf(CollectionWorld w) => w.saved.view('v')!.filter;

  group('the filter', () {
    testWidgets('counts as it is typed, and is one step', (t) async {
      final w = await open(t, CollectionTool.filter);
      expect(t.matching, '3 of 3 records match');
      await t.fill('rule-value-0', 'JIG');
      expect(t.matching, '1 of 3 records match');
      expect(w.editor.records, hasLength(3), reason: 'nothing is written yet');
      await t.hit('add-rule');
      await t.pick('rule-field-1', 'The number');
      await t.pick('rule-operator-1', '≥');
      await t.fill('rule-value-1', '700');
      expect(t.matching, '0 of 3 records match');
      await t.pick('match', 'Any rule');
      expect(t.matching, '2 of 3 records match');
      await t.hit('apply');
      expect(find.byType(Dialog), findsNothing);
      expect(
        filterOf(w),
        const CollectionFilter(
          match: 'any',
          rules: [
            CollectionRule('text', 'contains', value: 'JIG'),
            CollectionRule('number', 'ge', value: 700),
          ],
        ),
      );
      expect(w.editor.records, ['r1', 'r2']);
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r2.text', reason: 'the records have the keyboard again');
      w.c.undo();
      await w.settle();
      expect((filterOf(w), w.c.canUndo), (null, false));
    });

    testWidgets('has an editor of its value for each type', (t) async {
      final w = await open(t, CollectionTool.filter);
      await t.pick('rule-field-0', 'The date');
      await t.fill('rule-value-0', '24 December');
      expect(find.text('Type a date as 2026-12-24.'), findsOneWidget);
      await t.hit('apply');
      expect((t.problem, filterOf(w)), ('Correct the marked rule first.', null));
      await t.hit('rule-date-0');
      await t.tap(find.text('26'));
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(t.matching, '1 of 3 records match');
      await t.pick('rule-operator-0', 'is in the next');
      expect(t.widget<TextField>(_key('rule-value-0')).controller!.text, '', reason: 'days, not a date');
      await t.fill('rule-value-0', '7');
      expect(t.matching, '1 of 3 records match');
      await t.fill('rule-value-0', '1');
      expect(t.matching, '0 of 3 records match');
      await t.pick('rule-field-0', 'The choices');
      await t.pick('rule-operator-0', 'has all of');
      await t.hit('rule-choice-0-saw');
      expect(t.matching, '2 of 3 records match');
      await t.hit('rule-choice-0-drill');
      expect(t.matching, '1 of 3 records match');
      await t.hit('rule-choice-0-saw');
      await t.pick('rule-field-0', 'The checkbox');
      await t.pick('rule-operator-0', 'is off');
      expect(_key('rule-value-0'), findsNothing);
      await t.hit('apply');
      expect(filterOf(w)!.rules, const [CollectionRule('checkbox', 'isOff')]);
    });

    testWidgets('has rules up to the cap, and an unfinished one adds nothing', (t) async {
      final w = await open(t, CollectionTool.filter, limits: const CollectionLimits(rules: 2));
      await t.fill('rule-value-0', 'a');
      await t.hit('add-rule');
      expect(find.text('A filter holds 2 rules.'), findsOneWidget);
      expect(t.widget<ButtonStyleButton>(_key('add-rule')).enabled, isFalse);
      await t.hit('apply');
      expect(filterOf(w)!.rules, hasLength(1));
      await w.run(CollectionTool.filter);
      await t.hit('remove-rule-0');
      expect(t.matching, '3 of 3 records match');
      await t.hit('apply');
      expect(filterOf(w), isNull);
    });

    testWidgets('shows a rule that no longer fits with its reason, and keeps what isn\'t touched', (t) async {
      final odd = decoded({
        ...jsonOf(_all),
        'views': [
          {
            'id': 'v',
            'name': 'Table',
            'kind': 'table',
            'filter': {
              'match': 'all',
              'rules': [
                {'field': 'gone', 'op': 'contains', 'value': 'x'},
                {'field': 'number', 'op': 'contains', 'value': 'x', 'later': 1},
                {'field': 'text', 'op': 'sounds', 'value': 'x'},
                {'field': 'text', 'op': 'contains', 'value': 'l'},
              ],
              'later': true,
            },
          },
        ],
      });
      final w = await open(t, CollectionTool.filter, data: odd);
      for (final reason in [
        'Ignored. Its field is gone.',
        "Ignored. It doesn't go with the field's type.",
        'Ignored. It is from a newer version of Noted.',
      ]) {
        expect(find.text(reason, skipOffstage: false), findsOneWidget);
      }
      expect(t.matching, '2 of 3 records match');
      final before = filterOf(w)!;
      await t.fill('rule-value-3', 'lamp');
      await t.hit('apply');
      expect(filterOf(w)!.rules.sublist(0, 3), before.rules.sublist(0, 3));
      expect(filterOf(w)!.extra, before.extra);
      expect(w.editor.records, ['r3']);
    });

    testWidgets('reads 10,000 records once for a typed word', (t) async {
      final many = box(
        {
          for (var i = 0; i < 10000; i++) 'r$i': {'text': 'Record $i'},
        },
        fields: [
          {'id': 'text', 'name': 'The text', 'type': 'text'},
        ],
      );
      final w = await open(t, CollectionTool.filter, data: many);
      expect(t.matching, '10000 of 10000 records match');
      cellReads = 0;
      for (final text in ['9', '99', '999']) {
        await t.enterText(_key('rule-value-0'), text);
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(cellReads, 0);
      await t.pump(const Duration(milliseconds: 200));
      expect((cellReads, t.matching), (10000, '19 of 10000 records match'));
      await t.hit('apply');
      expect(w.editor.records, hasLength(19));
    });
  });

  group('the sort', () {
    testWidgets('has up to three fields with a direction, in one step', (t) async {
      final w = await open(t, CollectionTool.sort, field: 'checkbox');
      await t.pick('sort-direction-0', 'Descending');
      await t.hit('add-sort');
      await t.hit('add-sort');
      expect(find.text('A view sorts by 3 fields at most.'), findsOneWidget);
      expect(t.widget<ButtonStyleButton>(_key('add-sort')).enabled, isFalse);
      await t.hit('remove-sort-2');
      await t.pick('sort-field-1', 'The number');
      await t.hit('sort-up-1');
      await t.hit('apply');
      expect(w.saved.view('v')!.sort, const [
        CollectionSort('number'),
        CollectionSort('checkbox', descending: true),
      ]);
      expect(w.editor.records, ['r3', 'r1', 'r2']);
      w.c.undo();
      await w.settle();
      expect((w.saved.view('v')!.sort.length, w.c.canUndo), (0, false));
    });

    testWidgets('offers a field once, and without one it is the saved order', (t) async {
      final w = await open(
        t,
        CollectionTool.sort,
        data: changed(on(_all).setSort('v', const [CollectionSort('number')])).data,
      );
      await t.hit('add-sort');
      await t.hit('sort-field-1');
      expect(find.text('The number'), findsOneWidget, reason: 'only the first list has it');
      await t.tapAt(Offset.zero);
      await t.pumpAndSettle();
      await t.hit('remove-sort-0');
      await t.hit('remove-sort-0');
      expect(find.text('The saved order.'), findsOneWidget);
      await t.hit('apply');
      expect(w.editor.records, ['r1', 'r2', 'r3']);
    });
  });

  group('the fields', () {
    List<String> shown(CollectionWorld w) => [for (final (field, _) in w.editor.fields) field.id];

    testWidgets('are hidden, shown and ordered, a step each', (t) async {
      final w = await open(t, CollectionTool.fields, data: small);
      await t.hit('row-number');
      expect(shown(w), ['text', 'checkbox', 'choice']);
      await t.hit('row-menu-choice');
      await t.tap(find.text('Move up'));
      await t.pumpAndSettle();
      expect(shown(w), ['text', 'choice', 'checkbox']);
      expect(w.saved.fields.last.id, 'choice', reason: 'the box has its own order');
      await t.hit('row-number');
      final first = t.getCenter(_key('handle-text')), next = t.getCenter(_key('handle-number'));
      final drag = await t.startGesture(first, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 100));
      await drag.moveTo(Offset.lerp(first, next, 0.5)!);
      await t.pump(const Duration(milliseconds: 100));
      await drag.moveTo(next + const Offset(0, 6));
      await t.pump(const Duration(milliseconds: 300));
      await drag.up();
      await t.pumpAndSettle();
      expect(shown(w), ['number', 'text', 'choice', 'checkbox']);
      await t.hit('done');
      for (final before in [
        ['text', 'number', 'choice', 'checkbox'],
        ['text', 'choice', 'checkbox'],
        ['text', 'checkbox', 'choice'],
        ['text', 'number', 'checkbox', 'choice'],
      ]) {
        w.c.undo();
        await w.settle();
        expect(shown(w), before);
      }
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('of the box are ordered apart from the view\'s', (t) async {
      final w = await open(t, CollectionTool.fields, data: small);
      await t.hit('row-menu-choice');
      await t.tap(find.text('Move up'));
      await t.pumpAndSettle();
      await t.tap(find.text('The box'));
      await t.pumpAndSettle();
      await t.hit('row-menu-text');
      await t.tap(find.text('Move down'));
      await t.pumpAndSettle();
      expect([for (final field in w.saved.fields) field.id], ['number', 'text', 'checkbox', 'choice']);
      expect(shown(w), ['text', 'number', 'choice', 'checkbox']);
    });

    testWidgets('go by the keyboard alone', (t) async {
      final w = await open(t, CollectionTool.fields, data: small);
      Future<void> key(LogicalKeyboardKey key, {bool alt = false}) async {
        await w.key(key, alt: alt);
        await t.pumpAndSettle();
      }

      bool isOn(String id) => Focus.of(t.element(find.descendant(of: _key('row-$id'), matching: find.byType(Text)))).hasPrimaryFocus;
      for (var i = 0; i < 20 && !isOn('text'); i++) {
        await key(LogicalKeyboardKey.tab);
      }
      expect(isOn('text'), isTrue);
      await key(LogicalKeyboardKey.arrowDown, alt: true);
      expect((shown(w).first, isOn('text')), ('number', true), reason: 'the row keeps the keyboard');
      await key(LogicalKeyboardKey.arrowDown, alt: true);
      expect(shown(w), ['number', 'checkbox', 'text', 'choice']);
      await key(LogicalKeyboardKey.space);
      expect(shown(w), ['number', 'checkbox', 'choice']);
      await key(LogicalKeyboardKey.escape);
      expect(find.byType(Dialog), findsNothing);
      await key(LogicalKeyboardKey.arrowRight);
      expect(w.selection.column, greaterThan(0));
    });
  });

  group('a field\'s settings', () {
    testWidgets('change its name and unit as one step', (t) async {
      final w = await open(t, CollectionTool.fieldSettings, field: 'number');
      await t.fill('field-name', 'The text');
      await t.hit('done');
      expect(t.problem, 'Another field has that name.');
      await t.fill('field-name', 'Weight');
      await t.fill('field-unit', 'kg');
      await t.hit('done');
      expect(w.saved.field('number')!.heading, 'Weight (kg)');
      w.c.undo();
      await t.pump();
      expect((w.saved.field('number')!.heading, w.c.canUndo), ('The number (W)', false));
    });

    testWidgets('leave what was changed elsewhere and not here', (t) async {
      final w = await open(t, CollectionTool.fieldSettings, field: 'number');
      w.outsideEdit((c) => c.renameField('number', 'Theirs'));
      await t.pump();
      await t.fill('field-unit', 'kg');
      await t.hit('done');
      expect(w.saved.field('number')!.heading, 'Theirs (kg)');
    });

    testWidgets('add, rename, order and delete choices', (t) async {
      final w = await open(t, CollectionTool.fieldSettings, field: 'choice');
      List<String> names() => [for (final choice in w.saved.field('choice')!.choices) choice.name];
      await t.fill('new-choice', 'saw');
      await t.hit('add-choice');
      expect(names(), ['Saw', 'Drill', 'Lamp']);
      expect(t.widget<TextField>(_key('new-choice')).decoration!.errorText, isNotNull);
      await t.fill('new-choice', 'Plane');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(names(), ['Saw', 'Drill', 'Lamp', 'Plane']);
      expect(t.widget<TextField>(_key('new-choice')).focusNode!.hasFocus, isTrue, reason: 'the next one follows');
      await t.hit('row-saw');
      await t.enterText(find.byKey(collectionNameFieldKey), 'Jigsaws');
      await t.hit('name-done');
      await t.hit('row-menu-lamp');
      await t.tap(find.text('Move up'));
      await t.pumpAndSettle();
      expect(names(), ['Jigsaws', 'Lamp', 'Drill', 'Plane']);
      Future<void> delete(String id) async {
        await t.hit('row-menu-$id');
        await t.tap(find.text('Delete'));
        await t.pumpAndSettle();
      }

      final plane = w.saved.field('choice')!.choices.last.id;
      await delete(plane);
      expect(names(), hasLength(3), reason: 'nothing has it, so nothing is asked');
      await delete('lamp');
      expect(find.text('1 record has it, and loses it.'), findsOneWidget);
      // Another device gives it to one more meanwhile.
      w.outsideEdit((c) => c.commitText('r1', 'choice', 'Lamp'));
      await t.pump();
      await t.hit('delete-choice');
      expect(find.text('2 records have it, and lose it.'), findsOneWidget);
      expect(names(), hasLength(3));
      await t.hit('delete-choice');
      expect(names(), ['Jigsaws', 'Drill']);
      expect((w.cell('r1', 'choice'), w.cell('r3', 'choice')), ('', ''));
    });

    final ways = <String, Future<void> Function(WidgetTester t)>{
      'Escape': (t) async => t.sendKeyEvent(LogicalKeyboardKey.escape),
      'a tap outside': (t) => t.tapAt(const Offset(4, 4)),
      'the system\'s way back': (t) => t.binding.handlePopRoute(),
    };
    for (final MapEntry(key: way, value: leave) in ways.entries) {
      testWidgets('left by $way are written, and a refused text needs a second one', (t) async {
        final w = await open(t, CollectionTool.fieldSettings, field: 'number');
        Future<void> out() async {
          await leave(t);
          await t.pumpAndSettle();
        }

        await t.fill('field-name', 'Weight');
        await t.fill('field-unit', 'kg');
        await out();
        expect((find.byType(Dialog).evaluate().length, w.saved.field('number')!.heading), (0, 'Weight (kg)'));
        w.c.undo();
        await w.settle();
        expect((w.saved, w.c.canUndo), (_all, false));

        await w.run(CollectionTool.fieldSettings);
        await out();
        expect((find.byType(Dialog).evaluate().length, w.c.canUndo), (0, false), reason: 'nothing was typed');

        await w.run(CollectionTool.fieldSettings);
        await t.fill('field-name', 'The text');
        await out();
        expect((find.byType(Dialog).evaluate().length, t.problem), (1, 'Another field has that name.'));
        await t.fill('field-name', 'The date');
        await out();
        expect(find.byType(Dialog), findsOneWidget, reason: 'it is another text');
        await out();
        expect((find.byType(Dialog).evaluate().length, w.saved), (0, _all));

        await w.clickAt(w.heading('choice'));
        await w.run(CollectionTool.fieldSettings);
        await t.fill('new-choice', 'saw');
        await out();
        expect(t.widget<TextField>(_key('new-choice')).decoration!.errorText, isNotNull);
        await t.fill('new-choice', 'Plane');
        await out();
        expect(find.byType(Dialog), findsNothing);
        expect(w.saved.field('choice')!.choices.last.name, 'Plane');
      });
    }

    testWidgets('of a box that can\'t be written any more keep the text once, and close at once without one', (t) async {
      for (final typed in [true, false]) {
        final w = await open(t, CollectionTool.fieldSettings);
        if (typed) await t.fill('field-name', 'Mine');
        w.c.readOnly = true;
        await t.pump();
        await w.key(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        if (typed) {
          expect((find.byType(Dialog).evaluate().length, t.problem), (1, collectionLeftNotice));
          await w.key(LogicalKeyboardKey.escape);
          await t.pumpAndSettle();
        }
        expect((find.byType(Dialog).evaluate().length, w.saved), (0, _all));
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('take a choice that is still typed, and no unit for another type', (t) async {
      var w = await open(t, CollectionTool.fieldSettings, field: 'choice');
      await t.fill('new-choice', 'saw');
      await t.hit('done');
      expect(find.byType(Dialog), findsOneWidget);
      await t.fill('new-choice', 'Plane');
      await t.hit('done');
      expect(w.saved.field('choice')!.choices.last.name, 'Plane');
      await t.pumpWidget(const SizedBox());
      w = await open(t, CollectionTool.fieldSettings, field: 'number');
      await t.fill('field-unit', 'kg');
      await t.pick('field-type', 'Text');
      await t.hit('change-type');
      final unit = w.saved.field('number')!.unit;
      await t.hit('done');
      expect(w.saved.field('number')!.unit, unit);
    });

    testWidgets('show what a type change does before it is one step', (t) async {
      final data = box({
        for (final (i, text) in ['1', '2.50', '3', 'a', 'b', 'c', 'd', 'e', 'f'].indexed) 'r$i': {'text': text},
      });
      final w = await open(t, CollectionTool.fieldSettings, data: data);
      await t.pick('field-type', 'Number');
      final preview = find.byType(Dialog).last;
      for (final line in [
        '3 values convert.',
        "6 values don't fit. They are kept as text:",
        'e',
        'and 1 more',
        '1 value is written differently:',
        '2.50  →  2.5',
      ]) {
        expect(find.descendant(of: preview, matching: find.text(line)), findsOneWidget, reason: line);
      }
      expect(find.descendant(of: preview, matching: find.text('f')), findsNothing, reason: 'the first five');
      expect((w.saved, w.c.canUndo), (data, false));
      await t.hit('change-type');
      expect(w.saved.field('text')!.type, CollectionFieldType.number);
      expect(cellAt(w.saved, 'r3', 'text'), isA<KeptCell>());
      expect(find.byType(Dialog), findsOneWidget, reason: 'the settings stay');
      await t.hit('done');
      w.c.undo();
      await w.settle();
      expect((w.saved, w.c.canUndo), (data, false));
    });

    testWidgets('name the choices a type change makes, and page titles it doesn\'t keep', (t) async {
      final data = box({
        'r1': {
          'text': 'Router',
          'page': {'page': pageA, 'title': 'Home'},
        },
        'r2': {'text': 'router'},
      });
      await open(t, CollectionTool.fieldSettings, data: data);
      await t.pick('field-type', 'Choice');
      expect(find.text('1 choice is made:'), findsOneWidget);
      expect(find.text('These names differ from a choice only in case, and become that one:'), findsOneWidget);
      expect((find.text('Router').evaluate().isEmpty, find.text('router').evaluate().isEmpty), (false, false));
      await t.pumpWidget(const SizedBox());
      final w = await open(t, CollectionTool.fieldSettings, data: data, field: 'text');
      await t.hit('done');
      w.editor.select(w.selection);
      for (var i = 0; i < 9; i++) {
        await w.key(LogicalKeyboardKey.tab);
      }
      expect(w.editor.activeField!.id, 'page');
      await w.run(CollectionTool.fieldSettings);
      await t.pick('field-type', 'Web address');
      expect(find.text("1 page title isn't kept:"), findsOneWidget);
      expect(find.text('Home'), findsWidgets);
    });

    testWidgets('a type change whose data changed meanwhile does nothing, and says so', (t) async {
      final w = await open(t, CollectionTool.fieldSettings);
      await t.pick('field-type', 'Number');
      expect(find.text("3 values don't fit. They are kept as text:"), findsOneWidget);
      w.outsideEdit((c) => c.commitText('r1', 'text', '7'));
      await t.pump();
      final before = w.saved;
      await t.hit('change-type');
      expect((w.saved, t.problem), (before, 'The collection changed. Try again.'));
      expect(find.text('1 value converts.'), findsOneWidget, reason: 'what it would do now');
      await t.hit('change-type');
      expect((w.saved.field('text')!.type, w.cell('r1', 'text')), (CollectionFieldType.number, '7'));
    });
  });

  group('open while the page changes', () {
    final dialogs = <CollectionTool, Future<void> Function(WidgetTester t)>{
      CollectionTool.filter: (t) async {
        await t.fill('rule-value-0', 'saw');
        await t.hit('apply');
      },
      CollectionTool.sort: (t) => t.hit('apply'),
      CollectionTool.fields: (t) => t.hit('row-number'),
      CollectionTool.fieldSettings: (t) async {
        await t.fill('field-name', 'Mine');
        await t.hit('done');
      },
    };
    for (final MapEntry(key: tool, value: act) in dialogs.entries) {
      testWidgets('${tool.label}: the box is gone from the screen', (t) async {
        final w = await open(t, tool);
        final before = w.saved;
        final node = w.record;
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        await t.pump();
        await t.pump();
        await act(t);
        expect((t.problem, t.takeException()), (collectionLeftNotice, null));
        expect(w.c.page.node(w.id), isNull);
        w.c.applyExternal(w.c.page.insertNode(node), save: false);
        await t.pump();
        await act(t);
        expect((w.saved, t.problem), (before, collectionLeftNotice), reason: 'it is another editor\'s now');
      });

      testWidgets('${tool.label}: the page turned read-only', (t) async {
        final w = await open(t, tool);
        final before = w.saved;
        w.c.readOnly = true;
        await t.pump();
        await act(t);
        expect((w.saved, t.problem), (before, collectionLeftNotice));
      });

      testWidgets('${tool.label}: a change that isn\'t shown yet stops it once', (t) async {
        final w = await open(t, tool);
        w.outsideEdit((c) => c.commitText('r3', 'text', 'theirs'));
        final before = w.saved;
        // Before a frame shows it.
        final apply = switch (tool) {
          CollectionTool.fields => t.widget<InkWell>(_key('row-number')).onTap!,
          CollectionTool.fieldSettings => t.widget<ButtonStyleButton>(_key('done')).onPressed!,
          _ => t.widget<ButtonStyleButton>(_key('apply')).onPressed!,
        };
        if (tool == CollectionTool.fieldSettings) {
          t.widget<TextField>(_key('field-name')).controller!.text = 'Mine';
        }
        apply();
        await t.pumpAndSettle();
        expect((w.saved, t.problem), (before, 'The collection changed. Try again.'));
        expect(w.notice, isNull, reason: 'the dialog says it');
        await act(t);
        expect(w.saved, isNot(before));
        expect(w.cell('r3', 'text'), 'theirs');
      });
    }

    testWidgets('a field that was deleted has no settings to change', (t) async {
      final w = await open(t, CollectionTool.fieldSettings);
      w.outsideEdit((c) => c.deleteField('text'));
      await t.pumpAndSettle();
      expect((t.problem, _key('field-name').evaluate().length), ('This field was deleted, so nothing was changed.', 0));
      final before = w.saved;
      await t.hit('done');
      expect((w.saved, find.byType(Dialog).evaluate().length), (before, 0));
    });

    testWidgets('a view that was deleted gets no filter, sort or fields', (t) async {
      for (final tool in [CollectionTool.filter, CollectionTool.sort, CollectionTool.fields]) {
        final w = await open(t, tool, data: changed(on(_all).addView('Other', CollectionViewKind.table)).data);
        w.outsideEdit((c) => c.deleteView('v'));
        await t.pumpAndSettle();
        final before = w.saved;
        if (tool != CollectionTool.fields) await t.hit('apply');
        expect((w.saved, t.problem), (before, 'This view was deleted, so nothing was changed.'));
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a filter or a sort that was changed elsewhere is only replaced when asked again', (t) async {
      final w = await open(t, CollectionTool.filter);
      await t.fill('rule-value-0', 'saw');
      const theirs = CollectionFilter(rules: [CollectionRule('number', 'gt', value: 100)]);
      w.outsideEdit((c) => c.setFilter('v', theirs));
      await t.pump();
      await t.hit('apply');
      expect((filterOf(w), t.problem), (theirs, 'The filter was changed elsewhere. Apply again to replace it.'));
      await t.hit('apply');
      expect(filterOf(w)!.rules, const [CollectionRule('text', 'contains', value: 'saw')]);
      await w.run(CollectionTool.sort);
      w.outsideEdit((c) => c.setSort('v', const [CollectionSort('number')]));
      await t.pump();
      await t.hit('apply');
      expect(w.saved.view('v')!.sort, const [CollectionSort('number')]);
      expect(t.problem, 'The sort was changed elsewhere. Apply again to replace it.');
    });

    testWidgets('a rule on a field or a choice that was deleted isn\'t saved, and the dialog says which', (t) async {
      final w = await open(t, CollectionTool.filter, field: 'choice');
      await t.hit('rule-choice-0-saw');
      await t.hit('rule-choice-0-drill');
      w.outsideEdit((c) => c.deleteChoice('choice', 'drill'));
      await t.pumpAndSettle();
      await t.hit('apply');
      expect((filterOf(w), t.problem), (
        null,
        'The choice "Drill" was deleted, and is out of the rule now. Apply again to save it.',
      ));
      w.outsideEdit((c) => c.deleteField('choice'));
      await t.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await t.hit('apply');
        expect((filterOf(w), t.problem), (
          null,
          'The field "The choice" was deleted. Pick another one for its rule, or remove the rule.',
        ));
      }
      await t.pick('rule-field-0', 'The text');
      await t.fill('rule-value-0', 'l');
      await t.hit('apply');
      expect(filterOf(w)!.rules, const [CollectionRule('text', 'contains', value: 'l')]);
    });

    testWidgets('a stored rule whose field is deleted meanwhile doesn\'t come back', (t) async {
      final w = await open(
        t,
        CollectionTool.filter,
        data: changed(
          on(_all).setFilter('v', const CollectionFilter(rules: [CollectionRule('number', 'gt', value: 100)])),
        ).data,
      );
      w.outsideEdit((c) => c.deleteField('number'));
      await t.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await t.hit('apply');
        expect(filterOf(w)?.rules ?? const <CollectionRule>[], isEmpty);
        expect(t.problem, startsWith('The field "The number" was deleted.'));
      }
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('a sort by a field that was deleted isn\'t saved, and the dialog says which', (t) async {
      final w = await open(t, CollectionTool.sort, field: 'number');
      w.outsideEdit((c) => c.deleteField('number'));
      await t.pumpAndSettle();
      for (var i = 0; i < 2; i++) {
        await t.hit('apply');
        expect(w.saved.view('v')!.sort, isEmpty);
        expect(t.problem, 'The field "The number" was deleted. Pick another one, or remove it.');
      }
      await t.pick('sort-field-0', 'The text');
      await t.hit('apply');
      expect(w.saved.view('v')!.sort, const [CollectionSort('text')]);
    });

    testWidgets('a type change that was made elsewhere meanwhile says so, with the field\'s name', (t) async {
      final w = await open(t, CollectionTool.fieldSettings);
      await t.pick('field-type', 'Number');
      w.outsideEdit((c) => c.changeType(c.typeChange('text', CollectionFieldType.number)!));
      await t.pump();
      final before = w.saved;
      await t.hit('change-type');
      expect((w.saved, t.problem), (before, '"The text" has the type Number already.'));
      expect(find.text('Change "The text" to Number?'), findsOneWidget);
    });

    testWidgets('a rule whose field got another type shows it', (t) async {
      final w = await open(t, CollectionTool.filter, field: 'number');
      await t.fill('rule-value-0', '12');
      expect(t.matching, '1 of 3 records match');
      w.outsideEdit((c) => c.changeType(c.typeChange('number', CollectionFieldType.text)!));
      await t.pumpAndSettle();
      expect(find.text("Ignored. It doesn't go with the field's type."), findsOneWidget);
      expect(t.matching, '3 of 3 records match');
    });
  });

  group('the header', () {
    testWidgets('marks the filter, the sort and the fields that are set', (t) async {
      final handle = t.ensureSemantics();
      final hidden = changed(on(small).setHidden('v', 'choice', hidden: true)).data;
      final sorted = changed(on(hidden).setSort('v', const [CollectionSort('number')])).data;
      final w = CollectionWorld(t, sorted);
      await w.pump();
      expect(find.bySemanticsLabel('Filter'), findsOneWidget);
      expect(find.bySemanticsLabel('Sort: 1 field'), findsOneWidget);
      expect(find.bySemanticsLabel('Fields: 1 hidden'), findsOneWidget);
      await t.hit('filter');
      await t.fill('rule-value-0', 'l');
      await t.hit('apply');
      expect(find.bySemanticsLabel('Filter: 1 rule'), findsOneWidget);
      expect(find.descendant(of: _key('filter'), matching: find.text('1')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('has one menu below 400 units, with all of it', (t) async {
      final handle = t.ensureSemantics();
      final w = CollectionWorld(
        t,
        changed(on(small).setSort('v', const [CollectionSort('number')])).data,
        size: const Size(390, 400),
      );
      await w.pump();
      for (final id in ['filter', 'sort', 'fields', 'view-menu', 'add-view']) {
        expect(_key(id), findsNothing);
      }
      expect(find.byKey(collectionSearchKey), findsNothing);
      expect(find.bySemanticsLabel('Search and view. Sort: 1 field'), findsOneWidget);
      await t.hit('more');
      for (final label in ['Search records', 'Filter', 'Sort: 1 field', 'Fields', 'Field "The text"…']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('Add form view'), findsOneWidget);
      await t.tap(find.text('Field "The text"…'));
      await t.pumpAndSettle();
      await t.tap(find.text('Field settings'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_key('field-name')).controller!.text, 'The text');
      handle.dispose();
    });

    testWidgets('has no buttons where nothing can be changed', (t) async {
      final w = CollectionWorld(t, small);
      w.c.readOnly = true;
      await w.pump();
      for (final id in ['filter', 'sort', 'fields', 'add-view']) {
        expect(_key(id), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
      final narrow = CollectionWorld(t, small, size: const Size(330, 400));
      narrow.c.readOnly = true;
      await narrow.pump();
      expect(find.byKey(collectionSearchKey), findsNothing);
      await t.hit('open-search');
      expect(find.byKey(collectionSearchKey), findsOneWidget);
    });
  });

  testWidgets('a new field gets a unit, only as a number', (t) async {
    final w = CollectionWorld(t, small);
    await w.pump();
    await w.click('r1', 'text');
    await w.run(CollectionTool.addField);
    await t.enterText(find.byKey(collectionNameFieldKey), 'Mass');
    expect(_key('unit-field'), findsNothing);
    await t.pick('type-field', 'Number');
    await t.fill('unit-field', 'x' * 200);
    await t.hit('name-done');
    expect(find.textContaining('A unit has at most'), findsOneWidget);
    await t.fill('unit-field', 'kg');
    await t.hit('name-done');
    expect(w.saved.fields.last.heading, 'Mass (kg)');
    await w.run(CollectionTool.addField);
    await t.enterText(find.byKey(collectionNameFieldKey), 'Bought');
    await t.pick('type-field', 'Number');
    await t.fill('unit-field', 'kg');
    await t.pick('type-field', 'Date');
    await t.hit('name-done');
    expect((w.saved.fields.last.heading, w.saved.fields.last.unit), ('Bought', null));
  });

  for (final (what, text, touch) in [
    ('360 wide', 1.0, true),
    ('360 wide at 200 %', 2.0, true),
    ('360 wide at 200 % with a mouse', 2.0, false),
  ]) {
    testWidgets('nothing overflows, $what, and a screen reader can use it', (t) async {
      final handle = t.ensureSemantics();
      final w = CollectionWorld(t, _all, size: const Size(330, 420));
      await w.pump(window: const Size(360, 640), touch: touch, text: text);
      w.state.addRecord();
      await w.settle();
      w.c.undo();
      await w.settle();
      void fits(String at) => expect(t.takeException(), isNull, reason: '$what: $at');
      fits('the box');
      for (final tool in [CollectionTool.filter, CollectionTool.sort, CollectionTool.fields]) {
        await w.run(tool);
        await t.pumpAndSettle();
        fits(tool.label);
        if (tool == CollectionTool.filter) {
          await t.pick('rule-field-0', 'The choices');
          await t.pick('rule-field-0', 'The date');
          await t.fill('rule-value-0', 'no date');
          fits('a typed problem');
          expect(find.bySemanticsLabel('Rule 1'), findsOneWidget);
          expect(find.byTooltip('Remove rule 1'), findsOneWidget);
        }
        if (tool == CollectionTool.fields) {
          t.semantics.performAction(find.semantics.byLabel('The number'), SemanticsAction.tap);
          await t.pumpAndSettle();
          expect(w.saved.view('v')!.fields.where((field) => field.hidden).single.id, 'number');
        }
        if (touch) {
          await expectLater(t, meetsGuideline(iOSTapTargetGuideline), reason: '$what: ${tool.label}');
        }
        await w.key(LogicalKeyboardKey.escape);
        await t.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
      }
      w.editor.select(TableSelection(0, w.editor.columnOf('choice')));
      await w.settle();
      await w.run(CollectionTool.fieldSettings);
      await t.pumpAndSettle();
      fits('Field settings');
      await t.pick('field-type', 'Number');
      fits('a type change');
      handle.dispose();
    });
  }
}
