// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

void main() {
  final data = box({
    'r1': {
      'text': 'Jigsaw',
      'number': 12,
      'choice': 'saw',
      'choices': ['saw', 'drill'],
      'page': {'page': pageA, 'title': 'Home'}, //
    },
    'r2': {
      'text': 'Bulb',
      'number': {'odd': 1},
      'choice': 'lamp',
    },
    'r3': {},
  });
  final commands = on(data);

  group('values', () {
    test('a typed text sets the value and the time of change', () {
      final done = changed(commands.commitText('r3', 'number', '1,250'));
      expect(done.data.record('r3')!.values, {'number': 1250});
      expect(done.data.record('r3')!.changed, stamp);
      expect(done.records, ['r3']);
      expect(done.undo.applyTo(done.data).$1, data);
      expect(done.undo.applyTo(done.data).$1.record('r3')!.changed, isNull);
    });

    test('a text that does not fit is refused with what to type, and kept when forced', () {
      const said = {
        'number': 'Type a number as 1234.5.',
        'date': 'Type a date as 2026-12-24.',
        'checkbox': 'Type yes or no.',
        'url': 'Type a web address as example.com or https://example.com.',
        'page': 'Pick a page, or paste its link.',
        'choice': 'No choice has that name.',
        'choices': 'No choice has that name.',
      };
      said.forEach((field, message) {
        final outcome = commands.commitText('r3', field, 'about 12');
        expect((outcome as CollectionRefused).message, message);
        final forced = changed(commands.commitText('r3', field, 'about 12', forced: true)).data;
        expect(forced.record('r3')!.values, {
          field: {'text': 'about 12'},
        });
      });
    });

    test('nothing changes when the text or the value is the same', () {
      expect(commands.commitText('r1', 'text', 'Jigsaw'), isA<CollectionUnchanged>());
      expect(commands.commitText('r1', 'number', '012'), isA<CollectionUnchanged>());
      expect(commands.commitText('r1', 'choices', 'saw; DRILL'), isA<CollectionUnchanged>());
      expect(
        commands.commitText('r1', 'page', ' noted:page/$pageA'),
        isA<CollectionUnchanged>(),
        reason: 'keeps the title',
      );
      expect(commands.commitText('r3', 'text', ''), isA<CollectionUnchanged>());
      expect(commands.setCell('r1', 'number', const NumberCell(12.0)), isA<CollectionUnchanged>());
    });

    test('an empty text and a clear leave no key', () {
      expect(changed(commands.commitText('r1', 'text', '')).data.record('r1')!.values.containsKey('text'), isFalse);
      final cleared = changed(commands.clear(['r1', 'r3'], ['text', 'choice'])).data;
      expect(cleared.record('r1')!.values.keys, ['number', 'choices', 'page']);
      expect(cleared.record('r3')!.changed, isNull, reason: 'it had nothing to clear');
    });

    test('a value that is not read can only be cleared', () {
      expect(refusalOf(commands.commitText('r2', 'number', '5')), CollectionRefusalReason.unreadable);
      expect(refusalOf(commands.commitText('r2', 'number', 'x', forced: true)), CollectionRefusalReason.unreadable);
      expect(refusalOf(commands.setCell('r2', 'number', const NumberCell(5))), CollectionRefusalReason.unreadable);
      expect(
        refusalOf(
          commands.paste(
            [
              ['5'],
            ],
            records: ['r2'],
            fields: ['number'],
          ),
        ),
        CollectionRefusalReason.unreadable,
      );
      final cleared = changed(commands.clear(['r2'], ['number'])).data;
      expect(changed(on(cleared).commitText('r2', 'number', '5')).data.record('r2')!.values['number'], 5);
      final future = box(
        {'r': {}},
        fields: [
          {'id': 'f', 'name': 'F', 'type': 'rating'},
        ],
      );
      expect(refusalOf(on(future).commitText('r', 'f', '5')), CollectionRefusalReason.unreadable);
    });

    test('a picked value has to be one of the field', () {
      expect(changed(commands.setCell('r3', 'page', const PageCell(pageB, 'B'))).data.record('r3')!.values['page'], {
        'page': pageB,
        'title': 'B',
      });
      final both = ChoicesCell(fieldOf(data, 'choices').choices);
      expect(changed(commands.setCell('r3', 'choices', both)).data.record('r3')!.values['choices'], [
        'saw',
        'drill',
        'lamp',
      ]);
      expect(() => commands.setCell('r3', 'number', const TextCell('x')), throwsArgumentError);
      expect(() => commands.setCell('r3', 'date', const DateCell('2026-02-30')), throwsArgumentError);
      expect(
        changed(commands.setCell('r1', 'choices', const ChoicesCell([]))).data
            .record('r1')!
            .values
            .containsKey('choices'),
        isFalse,
      );
    });

    test('a missing choice is made only when asked, in the same step', () {
      final done = changed(commands.commitText('r1', 'choice', 'Plane', makeChoices: true));
      expect(textAt(done.data, 'r1', 'choice'), 'Plane');
      expect(fieldOf(done.data, 'choice').choices.last.name, 'Plane');
      expect(done.undo.applyTo(done.data).$1, data);
    });

    test('what is gone is said', () {
      for (final outcome in [
        commands.commitText('gone', 'text', 'x'),
        commands.commitText('r1', 'gone', 'x'),
        commands.addRecord(after: 'gone'),
        commands.moveRecords({'gone'}),
        commands.moveRecords({'r1'}, after: 'gone'),
        commands.deleteRecords({'gone'}),
        commands.renameField('gone', 'x'),
        commands.renameChoice('choice', 'gone', 'x'),
        commands.setSort('gone', const []),
        commands.setGroup('v', 'gone'),
      ]) {
        expect(refusalOf(outcome), CollectionRefusalReason.gone);
        expect((outcome as CollectionRefused).message, 'The collection changed. Try again.');
      }
    });
  });

  group('paste', () {
    test('it goes over the shown records and fields, the rest to new records', () {
      final done = changed(
        commands.paste(
          parseTabbedText('"two\nlines"\t5\r\n"a ""q"""\tabout 12\r\nnew\t\r\n'),
          records: ['r3', 'r1'],
          fields: ['text', 'number'],
        ),
      );
      expect(done.data.record('r3')!.values, {'text': 'two\nlines', 'number': 5});
      expect(done.data.record('r1')!.values, containsPair('text', 'a "q"'));
      expect(done.data.record('r1')!.values, containsPair('number', {'text': 'about 12'}));
      expect(done.kept, 1);
      expect(done.data.records.last.values, {'text': 'new'});
      expect(done.records, ['r3', 'r1', done.data.records.last.id]);
      expect(done.undo.applyTo(done.data).$1, data, reason: 'one step');
    });

    test('more columns than fields: refused until it is said what to do', () {
      final rows = parseTabbedText('a\tb\tc');
      expect(CollectionCommands.extraColumns(rows, ['page']), 2);
      expect(
        refusalOf(commands.paste(rows, records: ['r3'], fields: ['text'])),
        CollectionRefusalReason.tooManyColumns,
      );
      final left = changed(commands.paste(rows, records: ['r3'], fields: ['text'], more: PasteColumns.leaveOut)).data;
      expect(left.fields, data.fields);
      expect(left.record('r3')!.values, {'text': 'a'});
      final added = changed(commands.paste(rows, records: ['r3'], fields: ['text'], more: PasteColumns.add));
      expect(added.data.fields.skip(data.fields.length).map((field) => field.name), ['Column 10', 'Column 11']);
      expect(added.data.record('r3')!.values.values, ['a', 'b', 'c']);
      expect(added.undo.applyTo(added.data).$1, data);
    });

    test('a copy pastes back as it was, guarded texts and choices too', () {
      final source = box({
        'r1': {
          'text': '=SUM(A1)', 'longText': '-a\tb\n"c"', 'number': -5, 'date': '2026-12-24', 'checkbox': false, //
          'choice': 'saw', 'choices': ['lamp', 'saw'], 'url': 'example.com', 'page': {'page': pageA, 'title': ''},
        },
        'r2': {
          'text': '"quoted"',
          'longText': "'twas",
          'number': {'text': '+about'},
        },
        'r3': {},
      });
      final fields = [for (final field in source.fields) field.id];
      final text = copyValues(source, ['r1', 'r2'], fields);
      expect(text, contains("'=SUM(A1)"));
      final target = box({
        'a': {},
        'b': {'date': '2020-01-01'},
      });
      final done = changed(on(target).paste(parseTabbedText(text), records: ['a', 'b'], fields: fields)).data;
      expect(done.records.map((record) => record.values), source.records.take(2).map((record) => record.values));
    });

    test('missing choices are made once for the whole paste', () {
      final done = changed(
        commands.paste(
          [
            ['Plane'],
            ['PLANE'],
            ['Saw'],
          ],
          records: ['r1', 'r2', 'r3'],
          fields: ['choice'],
        ),
      ).data;
      expect(fieldOf(done, 'choice').choices.map((choice) => choice.name), ['Saw', 'Drill', 'Lamp', 'Plane']);
      expect([for (final id in idsOf(done)) textAt(done, id, 'choice')], ['Plane', 'Plane', 'Saw']);
    });
  });

  group('names', () {
    test('of fields, choices and views: one line, not blank, unique without case', () {
      for (final bad in ['', '  ', 'a\nb', 'x' * 101]) {
        expect(refusalOf(commands.renameField('text', bad)), CollectionRefusalReason.badName);
        expect(refusalOf(commands.addField(bad, CollectionFieldType.text)), CollectionRefusalReason.badName);
        expect(refusalOf(commands.addView(bad, CollectionViewKind.form)), CollectionRefusalReason.badName);
        expect(refusalOf(commands.addChoice('choice', bad)), CollectionRefusalReason.badChoiceName);
      }
      expect(refusalOf(commands.renameChoice('choice', 'saw', 'a;b')), CollectionRefusalReason.badChoiceName);
      expect(refusalOf(commands.renameField('text', 'THE NUMBER')), CollectionRefusalReason.fieldNameTaken);
      expect(refusalOf(commands.renameChoice('choice', 'saw', 'DRILL')), CollectionRefusalReason.choiceNameTaken);
      expect(refusalOf(commands.addView('table', CollectionViewKind.form)), CollectionRefusalReason.viewNameTaken);
      // Its own name in another case, and the longest one, are fine.
      expect(changed(commands.renameField('text', ' THE TEXT ')).data.fields.first.name, 'THE TEXT');
      expect(changed(commands.renameField('text', 'x' * 100)).data.fields.first.name, hasLength(100));
      expect(refusalOf(commands.setUnit('number', 'x' * 13)), CollectionRefusalReason.badUnit);
      expect(changed(commands.setUnit('number', 'x' * 12)).data.field('number')!.unit, hasLength(12));
      expect(refusalOf(commands.editField('number', name: 'x', unit: 'x' * 13)), CollectionRefusalReason.badUnit);
      expect(refusalOf(commands.editField('number', name: 'the text', unit: 'kg')), isNotNull);
      expect(commands.editField('number', name: 'The number ', unit: ' W'), isA<CollectionUnchanged>());
      expect(changed(commands.editField('number', name: 'x', unit: ' ')).data.field('number')!.heading, 'x');
    });

    test('a renamed field or choice, a move and a view change no record', () {
      for (final outcome in [
        commands.renameField('text', 'x'),
        commands.renameChoice('choice', 'saw', 'x'),
        commands.moveRecords({'r1'}, after: 'r3'),
        commands.setWidth('v', 'text', 50),
      ]) {
        expect({...changed(outcome).data.records}, {...data.records});
      }
    });
  });

  group('deleting', () {
    test('a choice in use: counted first, then out of values and rules', () {
      final filtered = changed(
        commands.setFilter(
          'v',
          const CollectionFilter(
            rules: [
              CollectionRule('choices', 'anyOf', value: ['saw', 'lamp']),
              CollectionRule('choice', 'anyOf', value: ['saw']),
            ],
          ),
        ),
      ).data;
      expect(on(filtered).choiceUses('choices', 'saw'), 1);
      expect(on(filtered).choiceUses('choices', 'lamp'), 0);
      var done = changed(on(filtered).deleteChoice('choices', 'saw'));
      expect(done.data.record('r1')!.values['choices'], ['drill']);
      expect(done.data.record('r1')!.changed, stamp);
      expect(done.data.record('r2')!.changed, isNull);
      expect(done.data.view('v')!.filter!.rules.map((rule) => rule.value), [
        ['lamp'],
        ['saw'],
      ]);
      expect(done.undo.applyTo(done.data).$1, filtered);
      done = changed(on(filtered).deleteChoice('choice', 'saw'));
      expect(done.data.record('r1')!.values.containsKey('choice'), isFalse);
      expect(ruleProblem(done.data, done.data.view('v')!.filter!.rules.last), CollectionRuleProblem.noValue);
    });

    test('a field with values: counted first; the last field and view stay', () {
      expect(commands.valueCount('text'), 2);
      final done = changed(commands.deleteField('text')).data;
      expect(done.records.every((record) => !record.values.containsKey('text')), isTrue);
      final one = box(
        {},
        fields: [
          {'id': 'a', 'name': 'A', 'type': 'text'},
        ],
      );
      expect(refusalOf(on(one).deleteField('a')), CollectionRefusalReason.lastField);
      expect(refusalOf(on(one).deleteView('v')), CollectionRefusalReason.lastView);
    });
  });

  test('a field added beside another in a view has its place there', () {
    // The view has another order than the box.
    final moved = changed(commands.moveFieldInView('v', 'number', after: 'url')).data;
    final done = changed(on(moved).addField('New', CollectionFieldType.text, after: 'number', inView: 'v'));
    final order = [for (final (field, _) in done.data.fieldsIn(done.data.view('v')!)) field.id];
    expect(order.indexOf(done.item!), order.indexOf('number') + 1);
    expect(done.data.fields.indexWhere((field) => field.id == done.item), 3);
    // Without a view it comes last in it, whatever its place in the box.
    final plain = changed(
      on(changed(commands.setWidth('v', 'page', 50)).data).addField('New', CollectionFieldType.text, after: 'text'),
    );
    expect(plain.data.fieldsIn(plain.data.view('v')!).last.$1.id, plain.item);
  });

  test('a starting point fills only a new box, in one step', () {
    final fresh = codec.create();
    final done = changed(on(fresh).start(emptyStart()));
    expect(done.data.fields.map((field) => (field.name, field.type)), [
      ('Name', CollectionFieldType.text),
      ('Notes', CollectionFieldType.longText),
    ]);
    expect(done.data.records, isEmpty);
    expect(done.data.views.single.kind, CollectionViewKind.table);
    expect(codec.isEmpty(done.data), isFalse);
    expect(codec.isEmpty(done.undo.applyTo(done.data).$1), isTrue);
    expect(refusalOf(on(done.data).start(emptyStart())), CollectionRefusalReason.gone);
  });

  group('caps', () {
    const few = CollectionLimits(records: 3, fields: 9, views: 1, choices: 3, textLength: 6, rules: 1, sorts: 1);
    final full = on(data, limits: few);

    test('each is refused past it, naming it, and not at it', () {
      final said = <CollectionOutcome, String>{
        full.addRecord(): 'A Collection box holds 3 records.',
        full.duplicateRecords({'r1'}): 'A Collection box holds 3 records.',
        full.paste(
          [
            ['a'],
          ],
          records: [],
          fields: ['text'],
        ): 'A Collection box holds 3 records.',
        full.addField('New', CollectionFieldType.text): 'A Collection box holds 9 fields.',
        full.paste(
          [
            ['a', 'b'],
          ],
          records: ['r1'],
          fields: ['text'],
          more: PasteColumns.add,
        ): 'A Collection box holds 9 fields.',
        full.addView('New', CollectionViewKind.form): 'A Collection box holds 1 views.',
        full.addChoice('choice', 'New'): 'A field holds 3 choices.',
        full.commitText('r1', 'text', '1234567'): 'A value holds 6 characters.',
        full.paste(
          [
            ['1234567'],
          ],
          records: ['r1'],
          fields: ['text'],
        ): 'A value holds 6 characters.',
        full.setSort('v', const [CollectionSort('text'), CollectionSort('number')]):
            'A view sorts by 1 fields at most.',
        full.setFilter(
          'v',
          const CollectionFilter(rules: [CollectionRule('text', 'empty'), CollectionRule('text', 'empty')]),
        ): 'A filter holds 1 rules.',
      };
      said.forEach((outcome, message) => expect((outcome as CollectionRefused).message, message));

      const room = CollectionLimits(records: 4, fields: 10, views: 2, choices: 4, textLength: 7, rules: 2, sorts: 2);
      final roomy = on(data, limits: room);
      for (final outcome in [
        roomy.addRecord(),
        roomy.duplicateRecords({'r1'}),
        roomy.addField('New', CollectionFieldType.text),
        roomy.addView('New', CollectionViewKind.form),
        roomy.addChoice('choice', 'New'),
        roomy.commitText('r1', 'text', '1234567'),
        roomy.setSort('v', const [CollectionSort('text'), CollectionSort('number')]),
        roomy.setFilter(
          'v',
          const CollectionFilter(rules: [CollectionRule('text', 'empty'), CollectionRule('text', 'empty')]),
        ),
      ]) {
        expect(outcome, isA<CollectionChanged>());
      }
    });

    test('a paste past the choices of a field keeps the text', () {
      final done = changed(
        full.paste(
          [
            ['Plane'],
          ],
          records: ['r1'],
          fields: ['choice'],
        ),
      );
      expect(done.data.record('r1')!.values['choice'], {'text': 'Plane'});
      expect(done.kept, 1);
    });

    test('the size is refused past it to the byte', () {
      final next = changed(commands.commitText('r3', 'text', 'some text')).data;
      final exact = on(data, limits: CollectionLimits(encodedBytes: next.bytes));
      expect(exact.commitText('r3', 'text', 'some text'), isA<CollectionChanged>());
      final under = on(data, limits: CollectionLimits(encodedBytes: next.bytes - 1));
      expect(refusalOf(under.commitText('r3', 'text', 'some text')), CollectionRefusalReason.tooLarge);
      expect((on(data, limits: const CollectionLimits()).limits.encodedBytes), 2 * 1024 * 1024);
      expect(
        collectionRefusalMessage(CollectionRefusalReason.tooLarge, const CollectionLimits()),
        'A Collection box holds 2 MB of data.',
      );
    });

    test('a box over every cap takes what does not make it grow', () {
      const none = CollectionLimits(
        encodedBytes: 1,
        records: 1,
        fields: 1,
        views: 0,
        choices: 1,
        textLength: 1,
        rules: 0,
        sorts: 0,
      );
      final over = on(data, limits: none);
      for (final outcome in [
        // The time of change is new, and isn't growth.
        over.commitText('r1', 'text', 'Jigsa'),
        over.commitText('r1', 'text', 'Sawjig'),
        over.commitText('r1', 'number', '7'),
        over.clear(['r1'], ['text']),
        over.moveRecords({'r1'}, after: 'r3'),
        over.deleteRecords({'r1'}),
        over.deleteField('text'),
        over.deleteChoice('choice', 'saw'),
        over.renameField('text', 'T'),
      ]) {
        expect(outcome, isA<CollectionChanged>());
      }
      expect(refusalOf(over.commitText('r1', 'text', 'Jigsaws')), CollectionRefusalReason.textTooLong);
      expect(refusalOf(over.commitText('r1', 'number', '123')), CollectionRefusalReason.tooLarge);
      expect(refusalOf(over.renameField('text', 'The longer text')), CollectionRefusalReason.tooLarge);
      expect(refusalOf(over.addRecord()), CollectionRefusalReason.tooManyRecords);
      // Its view is written with the edit, which isn't growth either.
      final bare = decoded(jsonOf(data)..remove('views'));
      expect(on(bare, limits: none).commitText('r1', 'text', 'Jigsa'), isA<CollectionChanged>());
    });

    test('a forced commit is never refused', () {
      const none = CollectionLimits(encodedBytes: 1, textLength: 1);
      final done = changed(on(data, limits: none).commitText('r3', 'text', 'x' * 40000, forced: true));
      expect(textAt(done.data, 'r3', 'text'), hasLength(40000));
    });
  });
}
