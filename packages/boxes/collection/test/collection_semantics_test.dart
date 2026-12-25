// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a screen reader hears of cells, headings, cards and form fields, and
// what is announced when the selection moves.

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// A record with a value of every type, and a blank one.
final CollectionData _all = box({
  'r1': {
    'text': 'Jigsaw',
    'longText': 'two\nlines',
    'number': 650,
    'date': '2026-12-26',
    'checkbox': true,
    'choice': 'saw',
    'choices': ['saw', 'drill'],
    'url': 'https://example.com/a',
    'page': {'page': pageA, 'title': 'Home'},
  },
  'r2': {},
});

void main() {
  late CollectionWorld w;
  late SemanticsHandle handle;

  Future<void> open(WidgetTester t, CollectionData data, {CollectionViewKind? kind, Size? size}) async {
    handle = t.ensureSemantics();
    final shown = kind == null ? null : changed(on(data).addView('Shown', kind));
    w = CollectionWorld(t, shown?.data ?? data, size: size ?? const Size(1360, 420));
    if (shown != null) w.module.showsView(w.id, shown.item!);
    await w.pump();
  }

  SemanticsNode node(String label) => find.semantics.byLabel(label).evaluate().single;
  List<String> said(WidgetTester t) => [for (final each in t.takeAnnouncements()) each.message];

  testWidgets('cells of every type say their heading, record and value', (t) async {
    await open(t, _all);
    await w.click('r1', 'text');
    for (final label in [
      'The text, record 1, Jigsaw',
      'The longText, record 1, two lines',
      'The number (W), record 1, 650',
      'The checkbox, record 1, Yes',
      'The choice, record 1, Saw',
      'The choices, record 1, Saw; Drill',
      'The page, record 1, Home',
      'The text, record 2, Blank',
      'The checkbox, record 2, No',
    ]) {
      expect(find.semantics.byLabel(label), findsOne, reason: label);
    }
    expect(find.semantics.byLabel(RegExp(r'^The date, record 1, .*2026')), findsOne);
    expect(node('The text, record 1, Jigsaw'), isSemantics(isSelected: true, hasTapAction: true));
    expect(node('The number (W), record 1, 650'), isSemantics(isSelected: false, hasTapAction: true));
    handle.dispose();
  });

  testWidgets('headings are headers with their type and sort, and open their menu', (t) async {
    await open(t, changed(on(_all).setSort('v', const [CollectionSort('number', descending: true)])).data);
    expect(node('The text, Text'), isSemantics(isHeader: true, hasTapAction: true));
    expect(node('The number (W), Number, sorted descending'), isSemantics(isHeader: true));
    expect(node('The number menu'), isSemantics(isButton: true, hasTapAction: true));
    t.semantics.tap(find.semantics.byLabel('The number menu'));
    await t.pumpAndSettle();
    expect(find.text('Sort ascending'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the header says its view, search, buttons and count', (t) async {
    await open(t, _all);
    await w.click('r1', 'text');
    expect(node('View Table'), isSemantics(isButton: true, isSelected: true));
    for (final label in ['Filter', 'Sort', 'Fields', 'View menu', 'Add view']) {
      expect(find.semantics.byLabel(label), findsAtLeast(1), reason: label);
    }
    expect(find.semantics.byLabel('2 records'), findsOne);
    handle.dispose();
  });

  testWidgets('the tabs and buttons of the header say that the keyboard can reach them, and when it has', (t) async {
    await open(t, small);
    await w.click('r1', 'text');
    const labels = ['View Table', 'View menu', 'Add view', 'Filter', 'Sort', 'Fields'];
    for (final label in labels) {
      expect(node(label), isSemantics(isFocusable: true, isFocused: false, isButton: true, hasTapAction: true), reason: label);
    }
    await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    await w.settle();
    for (final label in ['Clear search', 'Filter', 'Sort', 'Fields']) {
      await w.key(LogicalKeyboardKey.tab);
      // The semantics come with the frame after the one the focus moves in.
      await w.settle();
      for (final each in ['Clear search', ...labels]) {
        expect(node(each), isSemantics(isFocusable: true, isFocused: each == label), reason: '$each at $label');
      }
    }
    handle.dispose();
  });

  testWidgets('cards say their name, record and values, and which is selected', (t) async {
    await open(t, small, kind: CollectionViewKind.cards);
    await w.selectCard('r2');
    expect(
      node('Drill, record 2, The number (W) 800, The checkbox No, The choice Drill'),
      isSemantics(isButton: true, isSelected: true, hasTapAction: true),
    );
    expect(find.semantics.byLabel(RegExp('^Jigsaw, record 1, ')), findsOne);
    handle.dispose();
  });

  testWidgets('a form says its place, and each field with its value', (t) async {
    await open(t, _all, kind: CollectionViewKind.form, size: const Size(700, 760));
    expect(find.semantics.byLabel('Record 1 of 2'), findsOne);
    for (final label in ['The text, Jigsaw', 'The number (W), 650', 'The checkbox, Yes', 'The choices, Saw; Drill']) {
      expect(node(label), isSemantics(hasTapAction: true), reason: label);
    }
    await w.nextRecord();
    expect(find.semantics.byLabel('Record 2 of 2'), findsOne);
    expect(find.semantics.byLabel('The text, Blank'), findsOne);
    handle.dispose();
  });

  testWidgets('a move is announced once, in a table, cards and a form', (t) async {
    final cards = changed(on(small).addView('Cards', CollectionViewKind.cards));
    await open(t, changed(on(cards.data).addView('Form', CollectionViewKind.form)).data);
    await w.click('r1', 'text');
    said(t);
    await w.key(LogicalKeyboardKey.arrowDown);
    expect(said(t), ['The text, record 2, Drill, selected']);
    await w.key(LogicalKeyboardKey.arrowRight);
    expect(said(t), ['The number (W), record 2, 800, selected']);
    await w.type('5');
    await w.key(LogicalKeyboardKey.tab);
    expect(said(t), ['The checkbox, record 2, No, selected']);
    // Nothing moved, so nothing is said.
    await w.run(CollectionTool.copyCells);
    expect(said(t), isEmpty);
    w.outsideEdit((c) => c.setCell('r1', 'text', const TextCell('Other')));
    await w.settle();
    expect(said(t), isEmpty);

    await t.tap(find.text('Cards'));
    await w.settle();
    said(t);
    await w.key(LogicalKeyboardKey.end);
    expect(said(t), ['Lamp, record 3, The number (W) 12, The choice Lamp, selected']);
    await t.tap(find.text('Form'));
    await w.settle();
    said(t);
    await w.key(LogicalKeyboardKey.arrowDown);
    expect(said(t), hasLength(1));
    handle.dispose();
  });

  testWidgets('a search says how many it found', (t) async {
    await open(t, small);
    await w.click('r1', 'text');
    said(t);
    await w.key(LogicalKeyboardKey.keyL, ctrl: true, shift: true);
    await t.enterText(find.byKey(collectionSearchKey), 'lamp');
    await t.pump(const Duration(milliseconds: 200));
    await w.settle();
    expect(find.semantics.byLabel('1 of 3 records'), findsOne);
    handle.dispose();
  });
}

extension on CollectionWorld {
  /// Selects a card without opening it, as a right click does.
  Future<void> selectCard(String record) async {
    await clickAt(t.getCenter(find.byKey(ValueKey('collection-card-$record'))), buttons: 2);
    await key(LogicalKeyboardKey.escape);
    await settle();
  }

  Future<void> nextRecord() async {
    await t.tap(find.byKey(const ValueKey('collection-next-record')));
    await settle();
  }
}
