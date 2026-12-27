// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

void main() {
  final data = box({
    'r1': {
      'text': 'Jigsaw', 'longText': 'note', 'number': 12, 'choice': 'saw', 'choices': ['saw'], //
      'date': {'text': 'soon'}, 'page': {'odd': 1},
    },
    'r2': {},
  });

  CollectionDraft draft(String record, String field) => CollectionDraft.begin(data, record, field)!;

  /// The values of the "Recovered text" record that [outcome] made.
  Map<String, Object?> recovered(CollectionOutcome outcome) {
    final done = changed(outcome);
    expect(done.data.records.last.id, done.records.single);
    expect(done.data.records, hasLength(greaterThan(1)));
    return done.data.records.last.values;
  }

  test('it starts with the text of the value, and with none for a choice', () {
    expect(draft('r1', 'text').startText, 'Jigsaw');
    expect(draft('r1', 'number').startText, '12');
    expect(draft('r1', 'date').startText, 'soon');
    expect(draft('r1', 'choice').startText, '');
    expect(draft('r2', 'text').startText, '');
    expect(CollectionDraft.begin(data, 'r1', 'page'), isNull, reason: 'it can only be cleared');
    expect(CollectionDraft.begin(data, 'gone', 'text'), isNull);
    expect(CollectionDraft.begin(data, 'r1', 'gone'), isNull);
  });

  test('it is written to its cell; a text that does not fit is refused, and kept when forced', () {
    final number = draft('r1', 'number');
    expect(changed(number.commit(on(data), '007')).data.record('r1')!.values['number'], 7);
    expect(refusalOf(number.commit(on(data), 'about 7')), CollectionRefusalReason.notANumber);
    final forced = changed(number.commit(on(data), 'about 7', forced: true)).data;
    expect(forced.record('r1')!.values['number'], {'text': 'about 7'});
    expect(changed(number.commit(on(data), '')).data.record('r1')!.values.containsKey('number'), isFalse);
  });

  test('a text equal to its start text writes nothing, ever', () {
    final gone = changed(on(data).deleteRecords({'r1'})).data;
    for (final (at, forced) in [(data, false), (data, true), (gone, false), (gone, true)]) {
      expect(draft('r1', 'text').commit(on(at), 'Jigsaw', forced: forced), isA<CollectionUnchanged>());
      expect(draft('r1', 'choice').commit(on(at), '', forced: forced), isA<CollectionUnchanged>());
    }
  });

  group('after an outside change', () {
    test('of something else it is written where it was typed', () {
      var next = changed(on(data).commitText('r1', 'text', 'Other')).data;
      next = changed(on(next).moveRecords({'r1'}, after: 'r2')).data;
      next = changed(on(next).renameField('longText', 'Other')).data;
      final done = changed(draft('r1', 'longText').commit(on(next), 'typed'));
      expect(done.data.record('r1')!.values['longText'], 'typed');
      expect(done.data.record('r1')!.values['text'], 'Other');
      expect(done.data.records, hasLength(2));
    });

    test('of its value it goes to a new record in its field, and the value stays', () {
      final next = changed(on(data).commitText('r1', 'number', '13')).data;
      for (final forced in [false, true]) {
        final outcome = draft('r1', 'number').commit(on(next), '14', forced: forced);
        expect(recovered(outcome), {'text': 'Recovered text', 'number': 14});
        expect(changed(outcome).data.record('r1')!.values['number'], 13);
        expect(changed(outcome).undo.applyTo(changed(outcome).data).$1, next);
      }
      // One that doesn't fit is kept there.
      expect(recovered(draft('r1', 'number').commit(on(next), 'about 14')), {
        'text': 'Recovered text',
        'number': {'text': 'about 14'},
      });
    });

    test('that filled a blank cell, too', () {
      final next = changed(on(data).commitText('r2', 'longText', 'theirs')).data;
      final outcome = draft('r2', 'longText').commit(on(next), 'mine');
      expect(recovered(outcome), {'text': 'Recovered text', 'longText': 'mine'});
      expect(changed(outcome).data.record('r2')!.values['longText'], 'theirs');
    });

    test('that deleted its record', () {
      final next = changed(on(data).deleteRecords({'r1'})).data;
      expect(recovered(draft('r1', 'longText').commit(on(next), 'typed')), {
        'text': 'Recovered text',
        'longText': 'typed',
      });
      expect(recovered(draft('r1', 'text').commit(on(next), 'typed')), {
        'text': 'typed',
      }, reason: 'its field is the first');
    });

    test('that deleted its field: the text is in the first one, whatever its type', () {
      final next = changed(on(data).deleteField('longText')).data;
      expect(recovered(draft('r1', 'longText').commit(on(next), 'typed')), {'text': 'typed'});
      final date = changed(on(next).moveField('date')).data;
      expect(recovered(draft('r1', 'longText').commit(on(date), 'typed')), {
        'date': {'text': 'typed'},
      });
      expect(recovered(draft('r1', 'number').commit(on(changed(on(date).commitText('r1', 'number', '1')).data), '5')), {
        'date': {'text': 'Recovered text'},
        'number': 5,
      });
    });

    test('that made its value unreadable, or took everything', () {
      final retyped = decoded(
        jsonOf(data)
          ..['fields'] = [
            {'id': 'text', 'name': 'Text', 'type': 'text'},
            {'id': 'number', 'name': 'Number', 'type': 'date'},
          ],
      );
      expect(recovered(draft('r1', 'number').commit(on(retyped), '14')), {
        'text': 'Recovered text',
        'number': {'text': '14'},
      });
      final done = changed(draft('r1', 'number').commit(on(codec.create()), '14')).data;
      expect(done.fields.single.type, CollectionFieldType.text);
      expect(done.records.single.values.values, ['14']);
    });

    test('an emptied cell then writes nothing', () {
      final next = changed(on(data).commitText('r1', 'number', '13')).data;
      expect(draft('r1', 'number').commit(on(next), ''), isA<CollectionUnchanged>());
      expect(draft('r1', 'number').commit(on(next), '', forced: true), isA<CollectionUnchanged>());
    });

    test('the rescue ignores the caps, and so does a forced commit; a typed one does not', () {
      const none = CollectionLimits(encodedBytes: 1, records: 1, textLength: 1);
      final next = changed(on(data).deleteRecords({'r1'})).data;
      expect(
        recovered(draft('r1', 'longText').commit(on(next, limits: none), 'typed')),
        containsPair('longText', 'typed'),
      );
      expect(
        refusalOf(draft('r2', 'text').commit(on(data, limits: none), 'typed')),
        CollectionRefusalReason.textTooLong,
      );
      expect(draft('r2', 'text').commit(on(data, limits: none), 'typed', forced: true), isA<CollectionChanged>());
    });
  });

  group("a choice's typed text", () {
    test('names a choice: it is set, forced or not', () {
      for (final forced in [false, true]) {
        final done = changed(draft('r1', 'choice').commit(on(data), 'LAMP', forced: forced)).data;
        expect(done.record('r1')!.values['choice'], 'lamp');
        final several = changed(draft('r1', 'choices').commit(on(data), 'drill', forced: forced)).data;
        expect(several.record('r1')!.values['choices'], ['saw', 'drill'], reason: 'added to those there are');
      }
    });

    test('names none: refused until it is made; a forced commit never makes one', () {
      final open = draft('r2', 'choice');
      expect(refusalOf(open.commit(on(data), 'Plane')), CollectionRefusalReason.noSuchChoice);
      expect(textAt(changed(open.commit(on(data), 'Plane', makeChoices: true)).data, 'r2', 'choice'), 'Plane');
      final forced = changed(open.commit(on(data), 'Plane', makeChoices: true, forced: true)).data;
      expect(forced.record('r2')!.values['choice'], {'text': 'Plane'}, reason: 'the cell was blank');
      expect(forced.fields, data.fields);
    });

    test('forced over a value it goes to a new record, and the value stays', () {
      for (final (field, value) in [
        ('choice', 'saw'),
        ('choices', ['saw']),
      ]) {
        final outcome = draft('r1', field).commit(on(data), 'Plane', forced: true);
        expect(recovered(outcome), {
          'text': 'Recovered text',
          field: {'text': 'Plane'},
        });
        expect(changed(outcome).data.record('r1')!.values[field], value);
        expect(changed(outcome).data.fields, data.fields);
      }
    });
  });
}
