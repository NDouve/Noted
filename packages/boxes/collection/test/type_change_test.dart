// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

const Map<String, List<Object?>> samples = {
  'text': ['Jigsaw', 'a\nb', '12', 'Saw; Drill', 'Yes', 'example.com', '2026-12-24', 'noted:page/$pageA', 'about 12'],
  'longText': ['one\r\ntwo', 'x', '-5'],
  'number': [0, -1.5, 12, 1e-7, 123456789012345],
  'date': ['2026-12-24', '2024-02-29'],
  'checkbox': [true, false],
  'choice': ['saw', 'lamp'],
  'choices': [
    ['saw'],
    ['lamp', 'saw'],
  ],
  'url': ['https://example.com/a?b=c', 'example.com'],
  'page': [
    {'page': pageA, 'title': 'Home'},
    {'page': pageB, 'title': ''},
  ],
};

CollectionCommands titled(CollectionData data) =>
    CollectionCommands(data, clock: () => now, pageTitle: (id) => id == pageA ? 'Home' : null);

CollectionChanged convert(CollectionData data, String field, CollectionFieldType to) =>
    changed(titled(data).changeType(titled(data).typeChange(field, to)!));

void main() {
  for (final from in CollectionFieldType.values) {
    for (final to in CollectionFieldType.values) {
      if (from == to) continue;
      test('${from.name} to ${to.name} and back: nothing is lost', () {
        final values = [
          ...samples[from.name]!,
          {'text': 'kept 1/2'},
        ];
        final data = box({
          for (final (i, value) in values.indexed) 'r$i': {from.name: value},
          'blank': {},
          'odd': {
            from.name: {'odd': 1},
          },
        });
        final plan = titled(data).typeChange(from.name, to)!;
        final there = convert(data, from.name, to);
        expect(fieldOf(there.data, from.name).type, to);
        expect(there.undo.applyTo(there.data).$1, data, reason: 'one step');
        var fits = 0, kept = 0;
        for (final (i, _) in values.indexed) {
          final before = cellAt(data, 'r$i', from.name), after = cellAt(there.data, 'r$i', from.name);
          expect(after.plainText, before.plainText, reason: 'r$i');
          expect(after, isNot(isA<UnreadableCell>()));
          after is KeptCell ? kept++ : fits++;
          final same = there.data.record('r$i')!.values[from.name] == data.record('r$i')!.values[from.name];
          if (!same) expect(there.data.record('r$i')!.changed, stamp);
        }
        expect((plan.converted, plan.kept, plan.unreadable, plan.rewritten), (fits, kept, 1, 0));
        expect(there.data.record('blank'), data.record('blank'));
        expect(there.data.record('odd'), data.record('odd'), reason: 'a value that is not read stays');
        final back = convert(there.data, from.name, from).data;
        for (final (i, value) in values.indexed) {
          expect(cellAt(back, 'r$i', from.name).plainText, cellAt(data, 'r$i', from.name).plainText);
          // A kept text may fit now: as a text, or as a choice that is made.
          if (value is! Map || !value.containsKey('text')) expect(back.record('r$i')!.values[from.name], value);
        }
      });
    }
  }

  test('what fits which type', () {
    final texts = ['12', '2026-12-24', 'yes', 'example.com', 'noted:page/$pageA', 'Saw; Drill', 'a\nb'];
    final data = box({
      for (final (i, text) in texts.indexed) 'r$i': {'text': text},
    });
    const fits = {
      CollectionFieldType.number: {0},
      CollectionFieldType.date: {1},
      CollectionFieldType.checkbox: {2},
      CollectionFieldType.url: {3},
      CollectionFieldType.page: {4},
      CollectionFieldType.choice: {0, 1, 2, 3, 4},
      CollectionFieldType.choices: {0, 1, 2, 3, 4, 5},
    };
    fits.forEach((to, wanted) {
      final next = convert(data, 'text', to).data;
      expect(
        {
          for (final (i, _) in texts.indexed)
            if (cellAt(next, 'r$i', 'text') is! KeptCell) i,
        },
        wanted,
        reason: to.name,
      );
    });
  });

  test('the preview: the first five that are kept and that are written differently', () {
    final texts = ['1,250', '+45', '12.50', '5 W', '6W', '7.0', '8', 'a', 'b', 'c', 'd', 'e', '007'];
    final data = box({
      for (final (i, text) in texts.indexed) 'r$i': {'text': text},
    });
    final commands = on(changed(on(data).setUnit('text', 'W')).data);
    final plan = commands.typeChange('text', CollectionFieldType.number)!;
    expect((plan.converted, plan.rewritten, plan.kept), (7, 6, 6));
    expect(plan.firstRewritten, [('1,250', '1250'), ('+45', '45'), ('12.50', '12.5'), ('5 W', '5'), ('6W', '6')]);
    expect(plan.firstKept, ['a', 'b', 'c', 'd', 'e']);
  });

  test('the preview: page titles that will not be kept, and the first five', () {
    final titles = ['Home', '', 'Saw', 'Drill', 'Lamp', 'Axe', 'Plane'];
    final data = box({
      for (final (i, title) in titles.indexed)
        'r$i': {
          'page': {'page': pageA, 'title': title},
        },
      'kept': {
        'page': {'text': 'Shed'},
      },
    });
    for (final to in CollectionFieldType.values) {
      if (to == CollectionFieldType.page) continue;
      final plan = titled(data).typeChange('page', to)!;
      expect(plan.lostTitles, 6, reason: to.name);
      expect(plan.firstLostTitles, ['Home', 'Saw', 'Drill', 'Lamp', 'Axe'], reason: to.name);
    }
    expect(on(data).typeChange('text', CollectionFieldType.number)!.lostTitles, 0);
  });

  test('to a choice: names that differ in case become one, made up to the cap', () {
    final data = box({
      for (final (i, text) in ['Plane', 'plane', 'SAW', 'Axe', 'Saw'].indexed) 'r$i': {'text': text},
    });
    final plan = on(data).typeChange('text', CollectionFieldType.choice)!;
    expect(plan.newChoices.map((choice) => choice.name), ['Plane', 'SAW', 'Axe']);
    expect(plan.mergedNames, ['plane', 'Saw']);
    expect(plan.firstRewritten, [('plane', 'Plane'), ('Saw', 'SAW')]);
    final few = on(data, limits: const CollectionLimits(choices: 2)).typeChange('text', CollectionFieldType.choice)!;
    expect(few.newChoices.map((choice) => choice.name), ['Plane', 'SAW']);
    expect(few.firstKept, ['Axe']);
  });

  test('several choices to one: only a value with one; the choices keep their ids', () {
    final data = box({
      'r1': {
        'choices': ['saw'],
      },
      'r2': {
        'choices': ['saw', 'lamp'],
      },
    });
    final next = convert(data, 'choices', CollectionFieldType.choice).data;
    expect(next.record('r1')!.values['choices'], 'saw');
    expect(next.record('r2')!.values['choices'], {'text': 'Saw; Lamp'});
    expect(fieldOf(next, 'choices').choices, fieldOf(data, 'choices').choices);
  });

  test('between the texts nothing changes, whatever they hold', () {
    final data = box({
      'r': {'text': ' a\r\n\tb '},
      's': {'text': 'x' * 40000},
    });
    final done = convert(data, 'text', CollectionFieldType.longText).data;
    expect(done.records, data.records);
  });

  test('a type from a newer version, the same type, or an old plan: nothing', () {
    final data = box(
      {
        'r': {'f': 1},
      },
      fields: [
        {'id': 'f', 'name': 'F', 'type': 'rating'},
        {'id': 't', 'name': 'T', 'type': 'text'},
      ],
    );
    expect(on(data).typeChange('f', CollectionFieldType.text), isNull);
    expect(on(data).typeChange('t', CollectionFieldType.text), isNull);
    expect(on(data).typeChange('gone', CollectionFieldType.text), isNull);
    final plan = on(data).typeChange('t', CollectionFieldType.number)!;
    final next = changed(on(data).commitText('r', 't', 'typed since')).data;
    expect(refusalOf(on(next).changeType(plan)), CollectionRefusalReason.gone);
  });

  test('a change of type past the size is refused', () {
    final data = box({
      for (var i = 0; i < 50; i++) 'r$i': {'text': 'word $i'},
    });
    final commands = on(data, limits: CollectionLimits(encodedBytes: data.bytes + 100));
    expect(
      refusalOf(commands.changeType(commands.typeChange('text', CollectionFieldType.date)!)),
      CollectionRefusalReason.tooLarge,
    );
  });
}
