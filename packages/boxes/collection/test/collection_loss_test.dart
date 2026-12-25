// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

void main() {
  group('a value that is not read is only removed by a clear or a delete', () {
    // r1's values have other shapes than their fields; r2's field has a type
    // this version doesn't know.
    final data = box(
      {
        'r1': {
          'text': 'Jigsaw',
          'number': {'odd': 1},
          'choice': ['saw'],
          'choices': ['saw', 'gone'],
          'future': 4,
        },
        'r2': {
          'choices': ['saw', 'drill'],
          'future': {'text': 'kept', 'later': 1},
        },
        'r3': {},
      },
      fields: [
        ...fieldsJson,
        {'id': 'future', 'name': 'Future', 'type': 'rating'},
      ],
    );
    const odd = ['number', 'choice', 'choices', 'future'];
    Map<String, Object?> valuesOf(CollectionData of, String record) => of.record(record)!.values;

    test('a copy pasted onto itself changes nothing', () {
      final fields = [for (final field in data.fields) field.id];
      final rows = parseTabbedText(copyValues(data, idsOf(data), fields));
      expect(on(data).paste(rows, records: idsOf(data), fields: fields), isA<CollectionUnchanged>());
    });

    test('a pasted blank leaves it', () {
      final blank = [
        ['', '', '', ''],
        ['', '', '', ''],
      ];
      final outcome = on(data).paste(blank, records: ['r1', 'r2'], fields: odd);
      final after = outcome is CollectionChanged ? outcome.data : data;
      expect(valuesOf(after, 'r1'), valuesOf(data, 'r1'));
      expect(valuesOf(after, 'r2')['future'], valuesOf(data, 'r2')['future']);
      expect(valuesOf(after, 'r2').containsKey('choices'), isFalse, reason: 'one that is read is emptied');
    });

    test('a pasted text is refused', () {
      for (final (record, field) in [('r1', 'number'), ('r1', 'choices'), ('r2', 'future'), ('r3', 'future')]) {
        final outcome = on(data).paste(
          [
            ['5'],
          ],
          records: [record],
          fields: [field],
        );
        expect(refusalOf(outcome), CollectionRefusalReason.unreadable, reason: '$record $field');
      }
    });

    test('a cut leaves it, and a clear removes it', () {
      final cut = changed(on(data).cut(['r1', 'r2'], ['text', ...odd]));
      expect(valuesOf(cut.data, 'r1'), {...valuesOf(data, 'r1')}..remove('text'));
      expect(valuesOf(cut.data, 'r2'), {'future': valuesOf(data, 'r2')['future']});
      expect(cut.undo.applyTo(cut.data).$1, data);
      expect(on(data).cut(['r1'], odd), isA<CollectionUnchanged>());
      final cleared = changed(on(data).clear(['r1', 'r2'], odd)).data;
      expect(valuesOf(cleared, 'r1').keys, ['text']);
      expect(valuesOf(cleared, 'r2'), isEmpty);
    });

    test('a duplicate has it too', () {
      final done = changed(on(data).duplicateRecords({'r1', 'r2'}));
      final copies = done.records.map((id) => valuesOf(done.data, id));
      expect(copies, [valuesOf(data, 'r1'), valuesOf(data, 'r2')]);
    });

    test('a type change keeps it', () {
      for (final field in ['number', 'choice', 'choices']) {
        final commands = on(data);
        final done = changed(commands.changeType(commands.typeChange(field, CollectionFieldType.text)!));
        expect(valuesOf(done.data, 'r1')[field], valuesOf(data, 'r1')[field], reason: field);
      }
    });

    test('deleting a choice leaves it', () {
      expect(on(data).choiceUses('choices', 'saw'), 1);
      expect(on(data).choiceUses('choice', 'saw'), 0);
      final several = changed(on(data).deleteChoice('choices', 'saw')).data;
      expect(valuesOf(several, 'r1'), valuesOf(data, 'r1'));
      expect(valuesOf(several, 'r2')['choices'], ['drill']);
      final single = changed(on(data).deleteChoice('choice', 'saw')).data;
      expect(valuesOf(single, 'r1'), valuesOf(data, 'r1'));
    });

    test('a move keeps it', () {
      for (final outcome in [
        on(data).moveRecords({'r1'}, after: 'r3'),
        on(data).moveField('future'),
        on(data).moveFieldInView('v', 'number'),
        on(data).moveChoice('choices', 'lamp'),
      ]) {
        final after = changed(outcome).data;
        expect({...after.records}, {...data.records});
      }
    });
  });

  group('a number with more than 15 digits', () {
    const long = 0.30000000000000004;
    final data = box({
      'r1': {'number': long},
      'r2': {},
    });
    final copy = parseTabbedText(copyValues(data, ['r1'], ['number']));

    test('pasted onto itself stays as it is', () {
      expect(on(data).paste(copy, records: ['r1'], fields: ['number']), isA<CollectionUnchanged>());
    });

    test('pasted into another cell is that number or a kept text with its digits', () {
      final done = changed(on(data).paste(copy, records: ['r2'], fields: ['number']));
      expect(
        done.data.record('r2')!.values['number'],
        anyOf(long, {'text': '0.30000000000000004'}),
      );
      expect(textAt(done.data, 'r2', 'number'), '0.30000000000000004');
    });
  });
}
