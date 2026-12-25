// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_box_collection/src/ui/table_selection.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// Keys that arrive before a field has the keyboard: none of the sends here
/// pumps, so the records still have it.
extension on WidgetTester {
  Future<void> send(LogicalKeyboardKey key, [String? character]) => sendKeyEvent(key, character: character);

  Future<void> typeFast(String text) async {
    for (final character in text.split('')) {
      await send(LogicalKeyboardKey.keyA, character);
    }
  }

  Future<void> held(List<LogicalKeyboardKey> modifiers, LogicalKeyboardKey key) async {
    for (final modifier in modifiers) {
      await sendKeyDownEvent(modifier);
    }
    await send(key);
    for (final modifier in modifiers.reversed) {
      await sendKeyUpEvent(modifier);
    }
  }
}

Future<CollectionWorld> world(WidgetTester t, {CollectionData? data, double width = 900}) async {
  final w = CollectionWorld(t, data ?? small, size: Size(width, 420));
  await w.pump(window: const Size(1400, 900));
  return w;
}

Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

/// The draft is [text] with nothing selected and the caret at [caret], or at the
/// end.
void expectDraft(CollectionWorld w, String text, {int? caret}) {
  final value = w.editor.text.value;
  expect(value.text, text);
  expect(value.selection, TextSelection.collapsed(offset: caret ?? text.length));
}

/// Selects a cell that may be out of view, with the keyboard in the records.
Future<void> goTo(CollectionWorld w, String record, String field) async {
  await w.click('r1', 'text');
  w.editor.select(TableSelection(w.editor.rowOf(record), w.editor.columnOf(field)));
  await w.settle();
}

CollectionData withFields(String view) => box(
  {
    'r1': {'text': 'abcd', 'longText': 'one', 'number': 650, 'choice': 'saw'},
    'r2': {'text': 'Drill', 'number': 800},
  },
  view: {'kind': view},
);

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
    testWidgets('a number typed before the next frame stays in the cell, ${platform.name}', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      final w = await world(t);
      await w.click('r1', 'number');
      await t.typeFast('1234.5');
      await settle(t);
      expectDraft(w, '1234.5');
      expect(t.testTextInput.editingState!['text'], '1234.5');
      await w.enter();
      expect(w.cell('r1', 'number'), '1234.5');
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final (field, typed) in [
    ('text', 'Saw 2'),
    ('longText', 'a b c'),
    ('number', '-12.5'),
    ('date', '2026-12-24'),
    ('checkbox', 'yes'),
    ('choice', 'dri'),
    ('choices', 'lam'),
    ('url', 'example.com'),
    ('page', 'Garage'),
  ]) {
    testWidgets('a $field field keeps what is typed at once', (t) async {
      final w = await world(t, data: withFields('table'));
      await goTo(w, 'r2', field);
      await t.typeFast(typed);
      await settle(t);
      expectDraft(w, typed);
      expect(w.draft!.field, field);
    });
  }

  testWidgets('typing filters the choices and Enter takes the one highlighted', (t) async {
    final w = await world(t);
    await w.click('r1', 'choice');
    await t.typeFast('dri');
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(w.cell('r1', 'choice'), 'Drill');
    expect(w.active, 'r2.choice');
  });

  testWidgets('arrows at once walk the list of choices', (t) async {
    final w = await world(t);
    await w.click('r1', 'choice');
    await t.typeFast('l');
    await t.send(LogicalKeyboardKey.arrowDown);
    await t.send(LogicalKeyboardKey.arrowUp);
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(w.cell('r1', 'choice'), 'Drill');
  });

  testWidgets('several choices typed at once are all taken', (t) async {
    final w = await world(t, data: withFields('table'));
    await goTo(w, 'r2', 'choices');
    await t.typeFast('dri');
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('lam');
    await t.send(LogicalKeyboardKey.tab);
    await settle(t);
    expect(w.cell('r2', 'choices'), 'Drill; Lamp');
  });

  testWidgets('Backspace and Delete at once erase from the draft, not the cell', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.backspace);
    await t.send(LogicalKeyboardKey.delete);
    await t.typeFast('3');
    await settle(t);
    expectDraft(w, '13');
    expect(w.cell('r1', 'text'), 'Jigsaw');
  });

  testWidgets('Enter and Tab at once write the draft and move, and typing goes on', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.typeFast('ab');
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('cd');
    await t.send(LogicalKeyboardKey.tab);
    await t.typeFast('34');
    await t.send(LogicalKeyboardKey.arrowDown);
    await settle(t);
    expect(w.cell('r1', 'text'), 'ab');
    expect(w.cell('r2', 'text'), 'cd');
    expect(w.cell('r2', 'number'), '34');
    expect(w.active, 'r3.number');
  });

  testWidgets('Escape at once drops the draft and leaves the cell', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.typeFast('12');
    await t.send(LogicalKeyboardKey.escape);
    await settle(t);
    expect(w.draft, isNull);
    expect(w.cell('r1', 'text'), 'Jigsaw');
    expect(w.active, 'r1.text');
  });

  testWidgets('a draft typed at once stays with its record and field', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.typeFast('12');
    await w.click('r3', 'number');
    expect((w.cell('r1', 'text'), w.cell('r3', 'number')), ('12', '12'));
  });

  testWidgets('keys at once after F2 move the caret and edit, as in the field', (t) async {
    final w = await world(t, data: withFields('table'));
    await w.click('r1', 'text');
    await t.send(LogicalKeyboardKey.f2);
    await t.send(LogicalKeyboardKey.arrowLeft);
    await t.send(LogicalKeyboardKey.backspace);
    await t.typeFast('X');
    await t.send(LogicalKeyboardKey.home);
    await t.send(LogicalKeyboardKey.delete);
    await t.typeFast('Y');
    await t.send(LogicalKeyboardKey.arrowRight);
    await t.typeFast('Z');
    await t.send(LogicalKeyboardKey.end);
    await t.typeFast('!');
    await settle(t);
    expectDraft(w, 'YbZXd!');
    expect(w.cell('r1', 'text'), 'abcd');
  });

  testWidgets('Ctrl+A, Delete and Ctrl+Z at once stay in the draft', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.send(LogicalKeyboardKey.f2);
    await t.held([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyZ);
    await t.send(LogicalKeyboardKey.delete);
    await t.held([LogicalKeyboardKey.controlLeft], LogicalKeyboardKey.keyA);
    await t.typeFast('new');
    await settle(t);
    expectDraft(w, 'new');
    expect(w.cell('r1', 'text'), 'Jigsaw');
    expect(w.active, 'r1.text');
  });

  testWidgets('typing at once after a double click goes on from the cell text', (t) async {
    final w = await world(t);
    final at = w.place('r1', 'text');
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.typeFast('cd');
    await settle(t);
    expectDraft(w, 'Jigsawcd');
  });

  testWidgets('typing at once after adding a record', (t) async {
    final w = await world(t);
    await w.click('r1', 'text');
    await t.held([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyN);
    await t.typeFast('1234');
    await settle(t);
    expect(w.saved.records.length, 4);
    expectDraft(w, '1234');
    expect(w.draft!.record, w.order.last);
  });

  testWidgets('a form: Enter, typing, Tab to the next field and typing again', (t) async {
    final w = await world(t, data: withFields('form'));
    await w.clickAt(t.getCenter(find.byKey(const ValueKey('collection-form-text'))));
    await w.key(LogicalKeyboardKey.escape);
    await settle(t);
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('ef');
    await t.send(LogicalKeyboardKey.tab);
    await t.typeFast('xy');
    await t.send(LogicalKeyboardKey.arrowLeft);
    await t.typeFast('-');
    await settle(t);
    expect(w.cell('r1', 'text'), 'abcdef');
    expect(w.draft!.field, 'longText');
    // A long text is typed on from its end.
    expectDraft(w, 'onex-y', caret: 5);
  });

  testWidgets('a form opened from cards: typed at once, and after a settled Tab', (t) async {
    final w = await world(t, data: withFields('cards'));
    await w.clickAt(t.getTopLeft(find.byKey(recordCardsKey)) + const Offset(40, 30));
    await t.send(LogicalKeyboardKey.enter);
    await t.typeFast('12');
    await settle(t);
    expectDraft(w, 'abcd12');
    await w.key(LogicalKeyboardKey.escape);
    await t.send(LogicalKeyboardKey.tab);
    await t.typeFast('34');
    await settle(t);
    expect(w.draft!.field, 'longText');
    expectDraft(w, 'one34');
  });

  for (final (what, width) in [('a wide box', 900.0), ('a narrow box', 330.0)]) {
    for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
      testWidgets('text typed at once after Ctrl+Shift+L goes to the search, $what, ${platform.name}', (t) async {
        debugDefaultTargetPlatformOverride = platform;
        final w = await world(t, width: width);
        await w.click('r2', 'text');
        await t.held([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyL);
        await t.typeFast('lamq');
        await t.send(LogicalKeyboardKey.backspace);
        await settle(t);
        final search = t.widget<TextField>(find.byKey(collectionSearchKey));
        expect(w.draft, isNull);
        expect(search.controller!.text, 'lam');
        expect(search.controller!.selection, const TextSelection.collapsed(offset: 3));
        expect(search.focusNode!.hasPrimaryFocus, isTrue);
        expect(w.editor.records, ['r3']);
        expect(w.cell('r2', 'text'), 'Drill');
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }

  testWidgets('Enter and Escape typed at once after Ctrl+Shift+L act on the search', (t) async {
    final w = await world(t);
    await w.click('r2', 'text');
    await t.held([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyL);
    await t.typeFast('lam');
    await t.send(LogicalKeyboardKey.enter);
    await settle(t);
    expect(w.editor.search, 'lam');
    expect(w.active, 'r3.text');
    await t.held([LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.shiftLeft], LogicalKeyboardKey.keyL);
    await t.send(LogicalKeyboardKey.escape);
    await settle(t);
    expect(w.editor.search, '');
    expect(w.draft, isNull);
    await w.key(LogicalKeyboardKey.arrowDown);
    expect(w.active, 'r3.text');
  });
}
