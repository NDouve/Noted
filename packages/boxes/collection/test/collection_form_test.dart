// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The form: one record with a label over each value, as a view of its own and
// over a table. Its draft follows the same rules as a table's (design §8).

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/record_form.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMenuItem, notedLinkHost;

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// [small] with a long text field, and a form view `form` after its table.
final CollectionData _withForm = () {
  final noted = changed(on(small).addField('Notes', CollectionFieldType.longText, inView: 'v'));
  final written = changed(on(noted.data).commitText('r1', noted.item!, 'one\ntwo'));
  return changed(on(written.data).addView('Form', CollectionViewKind.form)).data;
}();
final String _notes = _withForm.fields.last.id;
final String _formView = _withForm.views.last.id;

Finder _value(String field) => find.byKey(ValueKey('collection-form-$field'));
Finder _button(String id) => find.byKey(ValueKey('collection-$id'));

extension on CollectionWorld {
  Future<void> tapValue(String field) async {
    await t.tapAt(t.getTopLeft(_value(field)) + const Offset(12, 12), kind: PointerDeviceKind.mouse);
    await settle();
  }

  Future<void> press(String id) async {
    await t.tap(_button(id), kind: PointerDeviceKind.mouse);
    await settle();
  }

  String get placeText => t.widget<Text>(find.byKey(const ValueKey('collection-place'))).data!;
}

void main() {
  Future<CollectionWorld> open(
    WidgetTester t, {
    CollectionData? data,
    CollectionLimits limits = const CollectionLimits(),
    bool touch = false,
    bool readOnly = false,
    Size size = const Size(600, 420),
  }) async {
    final w = CollectionWorld(t, data ?? _withForm, limits: limits, size: size);
    w.module.showsView(w.id, _formView);
    w.c.readOnly = readOnly;
    await w.pump(touch: touch);
    expect(find.byKey(recordFormKey), findsOneWidget);
    return w;
  }

  Future<CollectionWorld> typing(
    WidgetTester t, {
    String text = 'typed',
    String field = 'text',
    CollectionLimits limits = const CollectionLimits(),
  }) async {
    final w = await open(t, limits: limits);
    await w.press('next-record');
    await w.tapValue(field);
    await w.retype(text);
    expect(w.active, 'r2.$field');
    return w;
  }

  Map<String, String> last(CollectionWorld w) => {
    for (final field in w.saved.fields)
      if (w.cell(w.order.last, field.id) case final text when text.isNotEmpty) field.id: text,
  };

  group('the form', () {
    testWidgets('shows one record, says its place, and goes to the next and the previous one', (t) async {
      final w = await open(t);
      expect(w.placeText, '1 of 3');
      expect(find.text('Jigsaw'), findsOneWidget);
      expect(find.text('Drill'), findsNothing);
      expect(find.text('one\ntwo'), findsOneWidget, reason: 'all of a long text shows');
      await w.press('previous-record');
      expect(w.placeText, '1 of 3');
      await w.press('next-record');
      await w.press('next-record');
      expect((w.placeText, w.editor.activeRecord), ('3 of 3', 'r3'));
      await w.press('next-record');
      expect(w.placeText, '3 of 3');
      await w.press('previous-record');
      expect(w.placeText, '2 of 3');
    });

    testWidgets('follows the view\'s filter and sort', (t) async {
      final filtered = changed(
        on(_withForm).setFilter(
          _formView,
          const CollectionFilter(rules: [CollectionRule('number', 'gt', value: 100)]),
        ),
      ).data;
      final w = await open(
        t,
        data: changed(on(filtered).setSort(_formView, const [CollectionSort('number', descending: true)])).data,
      );
      expect((w.placeText, w.editor.activeRecord), ('1 of 2', 'r2'));
      await w.press('next-record');
      expect(w.editor.activeRecord, 'r1');
    });

    testWidgets('adds and deletes a record, a step each', (t) async {
      final w = await open(t);
      await w.press('form-add-record');
      expect((w.placeText, w.order.length), ('4 of 4', 4));
      expect(w.active, '${w.order.last}.text');
      await w.press('delete-record');
      expect(w.placeText, '3 of 3');
      expect(w.order, ['r1', 'r2', 'r3']);
      w.c.undo();
      await t.pump();
      expect(w.order.length, 4);
      w.c.undo();
      await t.pump();
      expect((w.order.length, w.c.canUndo), (3, false));
    });

    testWidgets('says when it is empty, with a way out', (t) async {
      final none = changed(
        on(_withForm).setFilter(
          _formView,
          const CollectionFilter(rules: [CollectionRule('number', 'gt', value: 5000)]),
        ),
      ).data;
      final w = await open(t, data: none);
      expect(w.placeText, 'No records');
      expect(find.text('No records match.'), findsOneWidget);
      await w.press('clear-filter');
      expect((w.placeText, w.saved.view(_formView)!.filter), ('1 of 3', null));
      w.c.undo();
      await t.pump();
      expect(find.text('No records match.'), findsOneWidget);
      await w.press('empty-add');
      expect((w.placeText, w.order.length), ('1 of 1', 4), reason: 'a new record is always visible');
    });

    testWidgets('has no record at all, and searches', (t) async {
      final w = await open(t, data: changed(on(_withForm).deleteRecords({'r1', 'r2', 'r3'})).data);
      expect(find.text('No records yet.'), findsOneWidget);
      expect(_button('clear-filter'), findsNothing);
      await w.press('empty-add');
      await t.enterText(find.byKey(collectionSearchKey), 'nothing');
      await t.pump(const Duration(milliseconds: 200));
      expect(find.text('No records match.'), findsOneWidget);
      await w.press('empty-clear-search');
      expect(w.placeText, '1 of 1');
    });

    testWidgets('builds only the shown record, of 10,000', (t) async {
      final many = decoded({
        ...jsonOf(_withForm),
        'records': [
          for (var i = 0; i < 10000; i++)
            {
              'id': 'r$i',
              'made': '2026-01-01T00:00:00Z',
              'values': {'text': 'Record $i', 'number': i},
            },
        ],
      });
      final w = await open(t, data: many);
      RecordFormState.built = 0;
      final queries = CollectionEditor.queries;
      await w.press('next-record');
      expect(RecordFormState.built, lessThanOrEqualTo(2 * w.editor.fields.length));
      expect((w.placeText, CollectionEditor.queries), ('2 of 10000', queries));
      await w.tapValue('text');
      RecordFormState.built = 0;
      final encodes = w.codec.encodes;
      await w.retype('a longer text');
      expect((RecordFormState.built, w.codec.encodes), (0, encodes));
    });
  });

  group('keys', () {
    testWidgets('Tab and the arrows go through the fields, Page Down through the records', (t) async {
      final w = await open(t);
      await w.tapValue('text');
      await w.key(LogicalKeyboardKey.escape);
      expect((w.draft, w.active), (null, 'r1.text'));
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active, 'r1.number');
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r1.checkbox');
      await w.key(LogicalKeyboardKey.tab, shift: true);
      expect(w.active, 'r1.number');
      await w.key(LogicalKeyboardKey.pageDown);
      expect(w.active, 'r2.number');
      await w.key(LogicalKeyboardKey.end);
      expect(w.active, 'r2.$_notes');
      await w.key(LogicalKeyboardKey.pageUp);
      await w.key(LogicalKeyboardKey.home);
      expect(w.active, 'r1.text');
      final bounds = w.record.bounds;
      await w.key(LogicalKeyboardKey.arrowRight);
      expect((w.active, w.record.bounds), ('r1.text', bounds));
      await w.key(LogicalKeyboardKey.pageUp, ctrl: true);
      expect(w.editor.view!.id, 'v');
    });

    testWidgets('typing replaces, Enter and Tab write and go to the next field', (t) async {
      final w = await open(t);
      await w.tapValue('text');
      await w.key(LogicalKeyboardKey.escape);
      await w.type('new');
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect(w.draft, isNotNull, reason: 'the arrows are the text\'s');
      await w.enter();
      expect((w.cell('r1', 'text'), w.active), ('new', 'r1.number'));
      await w.type('7');
      await w.key(LogicalKeyboardKey.tab);
      expect((w.cell('r1', 'number'), w.active), ('7', 'r1.checkbox'));
      await w.key(LogicalKeyboardKey.space, character: ' ');
      expect(w.cell('r1', 'checkbox'), 'No');
      w.c.undo();
      await t.pump();
      expect((w.cell('r1', 'checkbox'), w.cell('r1', 'number')), ('Yes', '7'));
    });

    testWidgets('in a long text Enter makes a line break, and typing goes on from its end', (t) async {
      final w = await open(t);
      await w.tapValue('text');
      await w.key(LogicalKeyboardKey.escape);
      await w.key(LogicalKeyboardKey.end);
      await w.key(LogicalKeyboardKey.keyA, character: '!');
      expect(w.draftText, 'one\ntwo!');
      await w.enter();
      expect((w.draftText, w.cell('r1', _notes)), ('one\ntwo!\n', 'one\ntwo'));
      final field = t.widget<TextField>(find.byKey(collectionCellEditorKey));
      expect((field.textInputAction, field.maxLines), (TextInputAction.newline, null));
      await w.retype('one\ntwo!\nthree\nfour\nfive\nsix');
      final high = t.getSize(find.byKey(collectionCellEditorKey)).height;
      await w.retype('one\ntwo!\nthree\nfour\nfive\nsix\nseven\neight');
      expect(t.getSize(find.byKey(collectionCellEditorKey)).height, greaterThan(high));
      await w.key(LogicalKeyboardKey.tab);
      expect(w.cell('r1', _notes), endsWith('eight'));
    });

    testWidgets('a paste goes into the field, and over no other record', (t) async {
      final w = await open(t);
      await w.tapValue('text');
      await w.key(LogicalKeyboardKey.escape);
      w.clipboard = 'a\nb\nc\n';
      await w.key(LogicalKeyboardKey.keyV, ctrl: true);
      await t.pump();
      expect((w.draftText, w.cell('r1', 'text')), ('a\nb\nc', 'Jigsaw'));
      await w.enter();
      expect((w.cell('r1', 'text'), w.cell('r2', 'text')), ('a\nb\nc', 'Drill'));
    });

    testWidgets('a choice is picked from the list in the form', (t) async {
      final w = await open(t);
      await w.tapValue('choice');
      expect(find.byKey(collectionChoicesKey), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('collection-choice-lamp')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.cell('r1', 'choice'), w.draft), ('Lamp', null));
    });
  });

  group('a tap', () {
    for (final touch in [false, true]) {
      testWidgets('opens the field under it, ${touch ? 'by touch' : 'with a mouse'}', (t) async {
        final w = await open(t, touch: touch);
        await t.tap(_value('number'), kind: touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse);
        await w.settle();
        expect((w.active, w.draftText), ('r1.number', '650'));
        await w.retype('8');
        await t.tapAt(
          t.getTopLeft(_value('text')) + const Offset(12, 12),
          kind: touch ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
        );
        await w.settle();
        expect((w.cell('r1', 'number'), w.active, w.draftText), ('8', 'r1.text', 'Jigsaw'));
        expect(t.testTextInput.hasAnyClients, isTrue);
      });
    }

    testWidgets('on a checkbox turns it; beside it, it only selects', (t) async {
      final w = await open(t);
      await w.tapValue('checkbox');
      expect(w.cell('r1', 'checkbox'), 'No');
      await t.tapAt(t.getTopLeft(_value('checkbox')) + const Offset(200, 12), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.cell('r1', 'checkbox'), w.active), ('No', 'r1.checkbox'));
    });

    testWidgets('of a screen reader edits, and turns a checkbox', (t) async {
      final handle = t.ensureSemantics();
      final w = await open(t, touch: true);
      Future<void> tap(String label) async {
        t.semantics.performAction(find.semantics.byLabel(label), SemanticsAction.tap);
        await w.settle();
      }

      expect(find.bySemanticsLabel('Record 1 of 3'), findsOneWidget);
      await tap('The text, Jigsaw');
      expect(w.draftText, 'Jigsaw');
      await w.retype('typed');
      await tap('The checkbox, Yes');
      expect((w.cell('r1', 'text'), w.cell('r1', 'checkbox')), ('typed', 'No'));
      await tap('Next record');
      expect(w.editor.activeRecord, 'r2');
      handle.dispose();
    });

    testWidgets('opens a link on a read-only page, also a screen reader\'s', (t) async {
      final handle = t.ensureSemantics();
      final linked = changed(
        on(
          box({
            'r1': {
              'text': 'Jigsaw',
              'url': 'example.com/a',
              'page': {'page': pageA, 'title': 'Home'},
            },
          }),
        ).addView('Form', CollectionViewKind.form),
      );
      final w = CollectionWorld(t, linked.data, size: const Size(600, 700));
      w.module.showsView(w.id, linked.item!);
      final host = notedLinkHost = FakeLinkHost();
      w.c.readOnly = true;
      await w.pump();
      await w.tapValue('url');
      expect(w.opened, ['https://example.com/a']);
      await t.tap(_value('page'));
      await w.settle();
      expect(host.opened, [pageA]);
      t.semantics.performAction(find.semantics.byLabel('The url, example.com/a'), SemanticsAction.tap);
      await w.tapValue('text');
      expect((w.opened.length, host.opened.length, w.draft), (2, 1, null));
      // On a page that can be edited there is a button for it.
      w.c.readOnly = false;
      await w.settle();
      await t.tap(_button('form-open-url'), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.opened.length, w.draft), (3, null));
      handle.dispose();
    });
  });

  group('a record opened from the table', () {
    Future<CollectionWorld> table(WidgetTester t) async {
      final w = CollectionWorld(t, _withForm);
      await w.pump();
      return w;
    }

    testWidgets('with Ctrl+Enter shows over it, and Esc goes back to the same cell', (t) async {
      final w = await table(t);
      await w.click('r2', 'number');
      await w.key(LogicalKeyboardKey.enter, ctrl: true);
      expect(find.byKey(recordFormKey), findsOneWidget);
      expect(find.byKey(recordTableKey), findsNothing);
      expect((w.placeText, w.active), ('2 of 3', 'r2.number'));
      await w.key(LogicalKeyboardKey.tab);
      expect(w.active, 'r2.checkbox');
      await w.key(LogicalKeyboardKey.escape);
      expect(find.byKey(recordFormKey), findsNothing);
      expect(w.active, 'r2.number');
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r3.number', reason: 'the records have the keyboard');
    });

    testWidgets('writes the draft first', (t) async {
      final w = await table(t);
      await w.click('r2', 'text');
      await w.type('typed');
      await w.key(LogicalKeyboardKey.enter, ctrl: true);
      expect((w.cell('r2', 'text'), w.editor.isRecordOpen, w.active), ('typed', true, 'r2.text'));
    });

    testWidgets('with its row\'s button, and closes with its own', (t) async {
      final w = await table(t);
      await w.click('r1', 'text');
      await w.clickAt(t.getCenter(_button('open-r3')));
      expect((w.placeText, w.editor.isRecordOpen), ('3 of 3', true));
      await w.press('close-record');
      expect((w.editor.isRecordOpen, w.active), (false, 'r3.text'));
    });

    testWidgets('Escape in a field drops the draft only', (t) async {
      final w = await table(t);
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.enter, ctrl: true);
      await w.type('typed');
      await w.key(LogicalKeyboardKey.escape);
      expect((w.editor.isRecordOpen, w.draft, w.cell('r1', 'text')), (true, null, 'Jigsaw'));
    });

    testWidgets('is closed by another view, and by a deleted one', (t) async {
      final w = await table(t);
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.enter, ctrl: true);
      await t.tap(_button('view-$_formView'), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.editor.isRecordOpen, w.editor.isForm), (false, true));
      expect(_button('close-record'), findsNothing);
      await w.key(LogicalKeyboardKey.escape);
      expect(find.byKey(recordFormKey), findsOneWidget);
    });

    testWidgets('also shows where nothing can be changed', (t) async {
      final w = CollectionWorld(t, _withForm);
      w.c.readOnly = true;
      await w.pump();
      await w.clickAt(t.getCenter(_button('open-r2')));
      expect(w.placeText, '2 of 3');
      expect(_button('delete-record'), findsNothing);
      await w.press('next-record');
      expect(w.placeText, '3 of 3');
      await w.press('close-record');
      expect(find.byKey(recordTableKey), findsOneWidget);
    });
  });

  group('a draft in the form', () {
    testWidgets('is written by the next record, the previous one, a new one and the search', (t) async {
      final w = await typing(t);
      await w.press('next-record');
      expect((w.cell('r2', 'text'), w.active), ('typed', 'r3.text'));
      await w.tapValue('text');
      await w.retype('three');
      await w.press('previous-record');
      expect((w.cell('r3', 'text'), w.active), ('three', 'r2.text'));
      await w.tapValue('text');
      await w.retype('two');
      await w.press('form-add-record');
      expect((w.cell('r2', 'text'), w.order.length), ('two', 4));
      await w.tapValue('text');
      await w.retype('four');
      await t.tap(find.byKey(collectionSearchKey), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.cell(w.order.last, 'text'), w.draft), ('four', null));
    });

    testWidgets('is written when the page is switched, the box goes, or the page turns read-only', (t) async {
      var w = await typing(t);
      w.c.commitOpenEditors();
      expect((w.cell('r2', 'text'), w.c.hasOpenEditorCommits), ('typed', false));
      await t.pumpWidget(const SizedBox());
      w = await typing(t);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      expect(w.cell('r2', 'text'), 'typed');
      w = await typing(t);
      w.c.readOnly = true;
      await w.settle();
      expect((w.cell('r2', 'text'), w.draft), ('typed', null));
      expect(_button('delete-record'), findsNothing);
      await w.tapValue('text');
      expect(w.draft, isNull);
    });

    testWidgets('stays through an outside change beside it, and shows it', (t) async {
      final w = await typing(t);
      w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
      await t.pump();
      expect(w.draftText, 'typed');
      expect(find.text('5'), findsOneWidget);
      await w.enter();
      expect((w.cell('r2', 'text'), w.cell('r2', 'number')), ('typed', '5'));
    });

    testWidgets('goes to "Recovered text" when its value was changed', (t) async {
      final w = await typing(t, field: 'number', text: '99');
      w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
      await t.pump();
      expect(find.textContaining('Your text will go to a new record'), findsOneWidget);
      await w.enter();
      expect((w.cell('r2', 'number'), w.order.length), ('5', 4));
      expect(last(w), {'text': 'Recovered text', 'number': '99'});
      expect((w.editor.activeRecord, w.notice), (w.order.last, collectionRecoveredNotice));
    });

    testWidgets('stays open, with its caret, when sync deletes the shown record', (t) async {
      final w = await typing(t);
      w.editor.text.selection = const TextSelection.collapsed(offset: 2);
      w.outsideEdit((c) => c.deleteRecords({'r2'}));
      await w.settle();
      expect(w.placeText, '2 of 2');
      expect(find.text('Lamp'), findsWidgets, reason: 'the next record shows');
      expect((w.draftText, w.editor.text.selection.baseOffset), ('typed', 2));
      expect(t.widget<TextField>(find.byKey(collectionCellEditorKey)).focusNode!.hasFocus, isTrue);
      await w.enter();
      expect((w.order.length, last(w)).toString(), (3, {'text': 'typed'}).toString());
    });

    testWidgets('stays open when sync deletes the last record, or its field', (t) async {
      var w = await typing(t);
      w.outsideEdit((c) => c.deleteRecords({'r1', 'r2', 'r3'}));
      await w.settle();
      expect((w.draftText, w.placeText), ('typed', 'No records'));
      await w.enter();
      expect(last(w), {'text': 'typed'});
      await t.pumpWidget(const SizedBox());
      w = await typing(t, field: 'number', text: '99');
      w.outsideEdit((c) => c.deleteField('number'));
      await w.settle();
      expect(w.draftText, '99');
      await w.enter();
      expect(last(w), {'text': '99'});
    });

    testWidgets('is kept by Focus view, both ways', (t) async {
      final w = await typing(t);
      w.c.enterFocusView(w.id);
      await w.settle();
      expect((w.draftText, w.cell('r2', 'text')), ('typed', 'Drill'));
      await t.tap(find.byKey(const ValueKey('leave-focus-view')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect((w.draftText, w.active), ('typed', 'r2.text'));
      await w.enter();
      expect(w.cell('r2', 'text'), 'typed');
    });

    testWidgets('that doesn\'t fit is refused, and nothing goes on without it', (t) async {
      final w = await typing(t, field: 'number', text: 'about 12');
      await w.enter();
      expect((w.draftText, w.notice != null), ('about 12', true));
      await w.press('next-record');
      expect((w.active, w.draftText), ('r2.number', 'about 12'));
      w.c.commitOpenEditors();
      expect(cellAt(w.saved, 'r2', 'number'), isA<KeptCell>().having((c) => c.text, 'text', 'about 12'));
    });

    testWidgets('over a cap stays open, and the host keeps it', (t) async {
      final w = await typing(t, limits: const CollectionLimits(textLength: 10));
      await w.retype('longer than ten');
      await w.press('delete-record');
      expect((w.order.length, w.draftText), (3, 'longer than ten'));
      w.c.commitOpenEditors();
      expect(w.cell('r2', 'text'), 'longer than ten');
    });
  });

  group('nothing goes on when the draft went to a recovered record:', () {
    final global = <String, Future<void> Function(CollectionWorld w)>{
      'next': (w) => w.press('next-record'),
      'previous': (w) => w.press('previous-record'),
      'add': (w) => w.press('form-add-record'),
      'delete': (w) => w.press('delete-record'),
      'Enter': (w) => w.enter(),
      'Tab': (w) => w.key(LogicalKeyboardKey.tab),
      'a tap on another field': (w) => w.tapValue('text'),
      'a tap on a checkbox': (w) => w.tapValue('checkbox'),
      'a view\'s tab': (w) => w.press('view-v'),
      'the filter button': (w) => w.press('filter'),
      'the sort button': (w) => w.press('sort'),
      'the fields button': (w) => w.press('fields'),
      'the button that adds a view': (w) => w.press('add-view'),
      'the view\'s menu': (w) => w.press('view-menu'),
      'a right click on another field': (w) =>
          w.clickAt(w.t.getCenter(_value('text')), buttons: kSecondaryButton),
    };
    Future<void> check(WidgetTester t, CollectionWorld w, Future<void> Function(CollectionWorld w) act) async {
      w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
      await t.pump();
      final before = w.saved, view = w.editor.view!.id;
      await act(w);
      await t.pumpAndSettle();
      expect(w.order, hasLength(4));
      expect(w.saved.withRecords(w.saved.records.sublist(0, 3)), before);
      expect(last(w), {'text': 'Recovered text', 'number': '99'});
      expect((w.editor.activeRecord, w.editor.view!.id, w.draft), (w.order.last, view, null));
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(NotedMenuItem<String>), findsNothing);
      expect(find.byKey(const ValueKey('context-menu')), findsNothing);
    }

    for (final MapEntry(key: what, value: act) in global.entries) {
      testWidgets(what, (t) async => check(t, await typing(t, field: 'number', text: '99'), act));
    }

    for (final (what, act) in <(String, Future<void> Function(CollectionWorld w))>[
      ('closing the record with its button', (w) => w.press('close-record')),
      ('the next one of an open record', (w) => w.press('next-record')),
    ]) {
      testWidgets(what, (t) async {
        final w = CollectionWorld(t, _withForm);
        await w.pump();
        await w.click('r2', 'number');
        await w.key(LogicalKeyboardKey.enter, ctrl: true);
        await w.type('99');
        await check(t, w, act);
        expect(w.editor.isRecordOpen, isTrue);
      });
    }
  });

  testWidgets('"Add view" offers a table and a form, and the form shows', (t) async {
    final w = CollectionWorld(t, small);
    await w.pump();
    await w.click('r2', 'text');
    await w.press('add-view');
    await t.pumpAndSettle();
    expect(find.text('Table'), findsNWidgets(2));
    expect(find.text('Form'), findsOneWidget);
    await t.tap(find.text('Form'));
    await t.pumpAndSettle();
    expect((w.saved.views.last.kind, w.editor.view!.name), (CollectionViewKind.form, 'Form'));
    expect(find.byKey(recordFormKey), findsOneWidget);
    w.c.undo();
    await w.settle();
    expect((w.saved.views.length, w.editor.view!.id), (1, 'v'));
  });

  for (final (what, text, touch) in [('360 wide', 1.0, true), ('360 wide at 200 %', 2.0, true), ('200 %', 2.0, false)]) {
    testWidgets('nothing overflows, $what', (t) async {
      final w = CollectionWorld(t, _withForm, size: const Size(330, 420));
      w.module.showsView(w.id, _formView);
      await w.pump(window: const Size(360, 640), touch: touch, text: text);
      expect(t.takeException(), isNull);
      for (final field in ['text', 'choice']) {
        await t.ensureVisible(_value(field));
        await t.tap(_value(field));
        await w.settle();
        expect((w.draft?.field, t.takeException()), (field, null));
      }
      w.outsideEdit((c) => c.deleteRecords({'r1', 'r2', 'r3'}));
      await w.settle();
      expect(t.takeException(), isNull);
      if (touch) {
        final size = t.getSize(_button('form-add-record'));
        expect(size.width >= 44 && size.height >= 44, isTrue);
      }
    });
  }
}
