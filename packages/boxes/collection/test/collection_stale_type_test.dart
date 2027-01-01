// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A draft whose field got another type on another device: the text goes to a
// "Recovered text" record as it was typed, never into the cell.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// Two records, the second one blank, with the fields [types] in that order.
CollectionData blank(List<String> types) => box(
  {'r1': const {}, 'r2': const {}},
  fields: [for (final type in types) fieldsJson.firstWhere((field) => (field! as Map)['id'] == type)],
);

void main() {
  Future<CollectionWorld> open(WidgetTester t, CollectionData data, {PickCollectionPage? pickPage}) async {
    final w = CollectionWorld(t, data, pickPage: pickPage);
    await w.pump();
    return w;
  }

  Future<CollectionWorld> typing(WidgetTester t, CollectionData data) async {
    final w = await open(t, data);
    await w.click('r2', 'text');
    await w.type('007');
    return w;
  }

  /// Another device gives [field] the type [to].
  void retyped(CollectionWorld w, String field, CollectionFieldType to) =>
      w.outsideEdit((c) => c.changeType(c.typeChange(field, to)!));

  void expectRecovered(CollectionWorld w, String field, Matcher value) {
    expect(w.order, hasLength(3));
    expect(cellAt(w.saved, 'r2', field), isA<BlankCell>());
    expect(cellAt(w.saved, w.order.last, field), value);
  }

  Matcher kept(String text) => isA<KeptCell>().having((cell) => cell.text, 'text', text);
  Matcher literal(String text) => isA<TextCell>().having((cell) => cell.text, 'text', text);

  Future<LinkablePage?> pickGarage(BuildContext context, NotedLinkHost host) => showDialog(
    context: context,
    builder: (context) => TextButton(
      onPressed: () => Navigator.pop(context, const LinkablePage(pageB, ['Pages', 'Garage'])),
      child: const Text('Pick Garage'),
    ),
  );

  group('the notice names the new record only when that is its name:', () {
    const unnamed = 'That value was changed or deleted. Your text is in a new record.';
    const named = 'That value was changed or deleted. Your text is in a new record, "Recovered text".';

    for (final isFirst in [true, false]) {
      final where = isFirst ? 'the first field' : 'a later field';
      List<String> fields(String type) => isFirst ? [type, 'checkbox'] : ['checkbox', type];

      testWidgets('a text typed in $where', (t) async {
        final w = await typing(t, blank(fields('text')));
        retyped(w, 'text', CollectionFieldType.number);
        await t.pump();
        await w.enter();
        expectRecovered(w, 'text', kept('007'));
        expect(w.notice, isFirst ? unnamed : named);
      });

      testWidgets('a choice picked in $where', (t) async {
        final w = await open(t, blank(fields('choice')));
        await w.click('r2', 'choice');
        await w.key(LogicalKeyboardKey.f2);
        retyped(w, 'choice', CollectionFieldType.text);
        await t.pump();
        await t.tap(find.byKey(const ValueKey('collection-choice-saw')), kind: PointerDeviceKind.mouse);
        await w.settle();
        expectRecovered(w, 'choice', literal('Saw'));
        expect(w.notice, isFirst ? unnamed : named);
      });
    }

    testWidgets('a text typed in the first field, which was deleted', (t) async {
      final w = await typing(t, blank(['text', 'longText']));
      w.outsideEdit((c) => c.deleteField('text'));
      await t.pump();
      await w.enter();
      expect(cellAt(w.saved, w.order.last, 'longText'), literal('007'));
      expect(w.notice, unnamed);
    });
  });

  group('007 in a Text field that became a Number is kept as typed', () {
    for (final (how, end) in <(String, Future<void> Function(WidgetTester t, CollectionWorld w))>[
      (
        'with Enter',
        (t, w) async {
          await t.pump();
          await w.enter();
        },
      ),
      ('with Enter, before the change shows', (t, w) => w.enter()),
      ('when the host asks', (t, w) async => w.c.commitOpenEditors()),
      (
        'when the box leaves the screen',
        (t, w) async {
          await t.pumpWidget(const SizedBox());
          await t.pump();
        },
      ),
    ]) {
      testWidgets(how, (t) async {
        final w = await typing(t, blank(['text', 'checkbox']));
        retyped(w, 'text', CollectionFieldType.number);
        await end(t, w);
        expectRecovered(w, 'text', kept('007'));
      });
    }

    testWidgets('and written in its cell when the type is back', (t) async {
      final w = await typing(t, blank(['text', 'checkbox']));
      retyped(w, 'text', CollectionFieldType.number);
      await t.pump();
      retyped(w, 'text', CollectionFieldType.text);
      await t.pump();
      await w.enter();
      expect((w.order.join(' '), w.cell('r2', 'text')), ('r1 r2', '007'));
    });

    testWidgets('and an unchanged text writes nothing', (t) async {
      final w = await open(t, blank(['text', 'checkbox']));
      await w.click('r2', 'text');
      await w.key(LogicalKeyboardKey.f2);
      retyped(w, 'text', CollectionFieldType.number);
      await t.pump();
      await w.enter();
      expect((w.order.join(' '), w.draft), ('r1 r2', null));
    });
  });

  testWidgets('a text whose field was deleted is no number in the first field', (t) async {
    final w = await typing(t, blank(['number', 'text']));
    w.outsideEdit((c) => c.deleteField('text'));
    await t.pump();
    await w.enter();
    expectRecovered(w, 'number', kept('007'));
  });

  testWidgets('a page picked for a field that became Text: its address is recovered', (t) async {
    final w = await open(t, blank(['checkbox', 'page']), pickPage: pickGarage);
    notedLinkHost = FakeLinkHost();
    await w.doubleClick('r2', 'page');
    retyped(w, 'page', CollectionFieldType.text);
    await t.pump();
    await t.tap(find.text('Pick Garage'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expectRecovered(w, 'page', literal(notedPageLink(pageB)));
    expect(w.notice, collectionRecoveredNotice);
  });

  for (final isShown in [false, true]) {
    testWidgets('a choice picked for a field that became Text${isShown ? ', as shown' : ''}: '
        'its name is recovered', (t) async {
      final w = await open(t, blank(['checkbox', 'choice']));
      await w.click('r2', 'choice');
      await w.key(LogicalKeyboardKey.f2);
      retyped(w, 'choice', CollectionFieldType.text);
      if (isShown) await t.pump();
      await t.tap(find.byKey(const ValueKey('collection-choice-saw')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(t.takeException(), isNull);
      expectRecovered(w, 'choice', literal('Saw'));
    });
  }

  for (final to in [CollectionFieldType.choice, CollectionFieldType.date, CollectionFieldType.page]) {
    testWidgets('a Text draft gets no controls of ${to.name}, and Enter recovers it', (t) async {
      final w = await open(t, blank(['text', 'choice']), pickPage: pickGarage);
      notedLinkHost = FakeLinkHost();
      // An earlier choice leaves the highlight on its place.
      await w.click('r1', 'choice');
      await w.key(LogicalKeyboardKey.f2);
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.arrowDown);
      await w.key(LogicalKeyboardKey.escape);
      await w.click('r2', 'text');
      await w.type('007');
      if (to == CollectionFieldType.choice) {
        // The field has choices to take, as another device made them.
        w.outsideEdit((c) => c.commitText('r1', 'text', 'Saw'));
      }
      retyped(w, 'text', to);
      await t.pump();
      expect(find.byType(ChoiceList), findsNothing);
      expect(find.byKey(const ValueKey('collection-pick')), findsNothing);
      await w.enter();
      await w.settle();
      expectRecovered(w, 'text', kept('007'));
    });
  }
}
