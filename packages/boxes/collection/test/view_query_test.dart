// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

final DateTime today = DateTime(2026, 12, 24, 23, 30);

List<String> shown(
  CollectionData data, {
  List<CollectionSort> sort = const [],
  CollectionFilter? filter,
  String search = '',
  Set<String> staying = const {},
  List<String> previous = const [],
}) => shownRecords(
  data,
  data.view('v')!.copyWith(sort: sort, filter: (filter,)),
  today: today,
  search: search,
  staying: staying,
  previous: previous,
);

/// Records with a value of [field] each, by id; and `blank`, `kept`
/// ("about 12") and `odd`, which isn't read.
CollectionData filled(String field, Map<String, Object?> values) => box({
  for (final MapEntry(:key, :value) in values.entries) key: {field: value},
  'blank': {},
  'kept': {
    field: {'text': 'about 12'},
  },
  'odd': {
    field: {'odd': 1},
  },
});

final Map<String, CollectionData> boxes = {
  for (final type in ['text', 'longText', 'url']) type: filled(type, {'a': 'Red Saw', 'b': 'saw', 'c': 'Lamp'}),
  'page': filled('page', {
    'a': {'page': pageA, 'title': 'Red Saw'},
    'b': {'page': pageA, 'title': 'saw'},
    'c': {'page': pageB, 'title': 'Lamp'},
  }),
  'number': filled('number', {'n4': 4, 'n5': 5, 'n6': 6}),
  'date': filled('date', {
    'd-7': '2026-12-17',
    'd-1': '2026-12-23',
    'd0': '2026-12-24',
    'd1': '2026-12-25',
    'd7': '2026-12-31',
    'd8': '2027-01-01', //
  }),
  'checkbox': filled('checkbox', {'on': true, 'off': false}),
  'choice': filled('choice', {'saw': 'saw', 'drill': 'drill', 'lamp': 'lamp'}),
  'choices': filled('choices', {
    'saw': ['saw'],
    'both': ['drill', 'saw'],
    'lamp': ['lamp'],
  }),
};

/// What each operator with a value shows, for each type it goes with.
const List<(List<String> types, String op, Object? value, Set<String> shown)> asked = [
  (['text', 'longText', 'url', 'page'], 'contains', 'SAW', {'a', 'b'}),
  (['text', 'longText', 'url', 'page'], 'contains', 'about', {'kept'}),
  (['text', 'longText', 'url', 'page'], 'notContains', 'saw', {'c', 'blank', 'kept', 'odd'}),
  (['text', 'longText', 'url', 'page'], 'notContains', 'about', {'a', 'b', 'c', 'blank', 'odd'}),
  (['text', 'longText', 'url', 'page'], 'is', 'Saw', {'b'}),
  (['text', 'longText', 'url', 'page'], 'is', 'ABOUT 12', {'kept'}),
  (['number'], 'eq', 5, {'n5'}),
  (['number'], 'eq', 5.0, {'n5'}),
  (['number'], 'ne', 5, {'n4', 'n6', 'blank', 'kept', 'odd'}),
  (['number'], 'lt', 5, {'n4'}),
  (['number'], 'le', 5, {'n4', 'n5'}),
  (['number'], 'gt', 5, {'n6'}),
  (['number'], 'ge', 5, {'n5', 'n6'}),
  (['date'], 'on', '2026-12-24', {'d0'}),
  (['date'], 'before', '2026-12-24', {'d-7', 'd-1'}),
  (['date'], 'after', '2026-12-24', {'d1', 'd7', 'd8'}),
  (['date'], 'nextDays', 7, {'d0', 'd1', 'd7'}),
  (['date'], 'nextDays', 0, {'d0'}),
  (['date'], 'pastDays', 1, {'d-1', 'd0'}),
  (['date'], 'pastDays', 7, {'d-7', 'd-1', 'd0'}),
  (['checkbox'], 'isOn', null, {'on'}),
  (['checkbox'], 'isOff', null, {'off', 'blank'}),
  (['choice'], 'anyOf', ['saw', 'lamp'], {'saw', 'lamp'}),
  (['choice'], 'noneOf', ['saw', 'lamp'], {'drill', 'blank', 'kept', 'odd'}),
  (['choices'], 'anyOf', ['saw', 'drill'], {'saw', 'both'}),
  (['choices'], 'allOf', ['saw', 'drill'], {'both'}),
  (['choices'], 'noneOf', ['drill'], {'saw', 'lamp', 'blank', 'kept', 'odd'}),
];

void main() {
  group('rules', () {
    for (final (types, op, value, wanted) in asked) {
      for (final type in types) {
        test('$type $op $value', () {
          final data = boxes[type]!;
          final rule = CollectionRule(type, op, value: value);
          expect(ruleProblem(data, rule), isNull);
          expect(shown(data, filter: CollectionFilter(rules: [rule])).toSet(), wanted);
        });
      }
    }

    test('every operator of every type is asked above, or here for all types', () {
      for (final type in CollectionFieldType.values) {
        final data = boxes[type.name]!, all = idsOf(data).toSet();
        final keys = {for (final operator in CollectionOperator.forType(type)) operator.key};
        expect(keys, {
          for (final (types, op, _, _) in asked)
            if (types.contains(type.name)) op,
          'empty',
          'notEmpty',
          'misfit',
        });
        Set<String> by(String op) =>
            shown(data, filter: CollectionFilter(rules: [CollectionRule(type.name, op)])).toSet();
        expect(by('empty'), {'blank'});
        expect(by('notEmpty'), all.difference({'blank'}));
        expect(by('misfit'), {'kept', 'odd'});
        // An operator of another type is ignored, and says so.
        for (final operator in CollectionOperator.values) {
          if (keys.contains(operator.key)) continue;
          final rule = CollectionRule(type.name, operator.key, value: 1);
          expect(ruleProblem(data, rule), CollectionRuleProblem.wrongType);
          expect(shown(data, filter: CollectionFilter(rules: [rule])), idsOf(data));
        }
      }
    });

    test('a rule that can not be asked is ignored and says why', () {
      final data = boxes['number']!;
      final problems = <CollectionRule, CollectionRuleProblem>{
        const CollectionRule('gone', 'empty'): CollectionRuleProblem.fieldGone,
        const CollectionRule('number', 'later'): CollectionRuleProblem.unknown,
        const CollectionRule('number', 'eq'): CollectionRuleProblem.noValue,
        const CollectionRule('number', 'eq', value: '5'): CollectionRuleProblem.noValue,
        const CollectionRule('text', 'contains', value: ''): CollectionRuleProblem.noValue,
        const CollectionRule('date', 'on', value: '1/2/26'): CollectionRuleProblem.noValue,
        const CollectionRule('date', 'nextDays', value: -1): CollectionRuleProblem.noValue,
        const CollectionRule('choice', 'anyOf', value: ['gone']): CollectionRuleProblem.noValue,
      };
      problems.forEach((rule, problem) {
        expect(ruleProblem(data, rule), problem);
        for (final match in ['all', 'any']) {
          expect(
            shown(
              data,
              filter: CollectionFilter(match: match, rules: [rule]),
            ),
            idsOf(data),
          );
          expect(
            shown(
              data,
              filter: CollectionFilter(match: match, rules: [rule, const CollectionRule('number', 'gt', value: 5)]),
            ),
            ['n6'],
          );
        }
      });
    });

    test('match all or any', () {
      const rules = [CollectionRule('number', 'gt', value: 4), CollectionRule('number', 'lt', value: 6)];
      expect(shown(boxes['number']!, filter: const CollectionFilter(rules: rules)), ['n5']);
      expect(
        shown(
          boxes['number']!,
          filter: const CollectionFilter(match: 'any', rules: rules),
        ),
        ['n4', 'n5', 'n6'],
      );
    });
  });

  group('sort', () {
    void sorts(String field, Map<String, Object?> values, List<String> up, List<String> down) {
      test(field, () {
        final data = box({
          'blank1': {},
          'odd': {
            field: {'odd': 1},
          },
          'keptB': {
            field: {'text': 'b'},
          },
          for (final MapEntry(:key, :value) in values.entries) key: {field: value},
          'keptA': {
            field: {'text': 'A'},
          },
          'blank2': {},
        });
        expect(shown(data, sort: [CollectionSort(field)]), [...up, 'keptA', 'keptB', 'odd', 'blank1', 'blank2']);
        expect(shown(data, sort: [CollectionSort(field, descending: true)]), [
          ...down, 'keptB', 'keptA', 'odd', 'blank1', 'blank2', //
        ]);
      });
    }

    // Equal ones keep the saved order in both directions.
    sorts('text', {'b': 'b', 'C': 'C', 'a1': 'a', 'a2': 'A'}, ['a1', 'a2', 'b', 'C'], ['C', 'b', 'a1', 'a2']);
    sorts('number', {'x': 10, 'y': 9, 'z': -1, 'z2': -1.0}, ['z', 'z2', 'y', 'x'], ['x', 'y', 'z', 'z2']);
    sorts('date', {'x': '2027-01-01', 'y': '2026-12-31'}, ['y', 'x'], ['x', 'y']);
    sorts('checkbox', {'on': true, 'off': false}, ['off', 'on'], ['on', 'off']);
    sorts('choice', {'lamp': 'lamp', 'drill': 'drill', 'saw': 'saw'}, ['saw', 'drill', 'lamp'], [
      'lamp',
      'drill',
      'saw',
    ]);
    sorts(
      'choices',
      {
        'dl': ['drill', 'lamp'],
        'd': ['drill'],
        's': ['saw', 'lamp'],
      },
      ['s', 'd', 'dl'],
      ['dl', 'd', 's'],
    );
    sorts(
      'page',
      {
        'z': {'page': pageA, 'title': 'z'},
        'y': {'page': pageB, 'title': 'Y'},
      },
      ['y', 'z'],
      ['z', 'y'],
    );

    test('by several fields, and by one that is gone', () {
      final data = box({
        'a': {'text': 'x', 'number': 2},
        'b': {'text': 'y', 'number': 1},
        'c': {'text': 'x', 'number': 1},
      });
      expect(shown(data, sort: const [CollectionSort('text'), CollectionSort('number')]), ['c', 'a', 'b']);
      expect(shown(data, sort: const [CollectionSort('gone'), CollectionSort('text', descending: true)]), [
        'b',
        'a',
        'c',
      ]);
    });
  });

  test('search looks in every field, without case, and finds kept texts and titles', () {
    final data = box({
      'a': {'text': 'Jigsaw'},
      'b': {
        'choices': ['drill', 'saw'],
      },
      'c': {
        'number': {'text': 'about a sawmill'},
      },
      'd': {
        'page': {'page': pageA, 'title': 'Saw list'},
      },
      'e': {'number': 12, 'text': 'x'},
      'f': {
        'text': {'odd': 1},
      },
    });
    expect(shown(data, search: ' SAW '), ['a', 'b', 'c', 'd']);
    expect(shown(data, search: '12'), ['e']);
    expect(shown(data, search: '?'), isEmpty);
    expect(
      shown(
        data,
        search: 'saw',
        filter: const CollectionFilter(rules: [CollectionRule('text', 'empty')]),
      ),
      ['b', 'c', 'd'],
    );
  });

  group('the records that are worked on stay put', () {
    final data = box({
      for (final (i, text) in ['b', 'd', 'a', 'c'].indexed) 'r$i': {'text': text},
    });
    const sort = [CollectionSort('text')];
    const filter = CollectionFilter(rules: [CollectionRule('text', 'notContains', value: 'z')]);
    final before = shown(data, sort: sort, filter: filter);

    List<String> after(CollectionData data, Set<String> staying, [String search = '']) =>
        shown(data, sort: sort, filter: filter, staying: staying, previous: before, search: search);

    test('one that the sort or the filter would move or hide', () {
      expect(before, ['r2', 'r0', 'r3', 'r1']);
      final moved = changed(on(data).commitText('r0', 'text', 'zz')).data;
      expect(after(moved, {'r0'}), before);
      expect(after(moved, {}), ['r2', 'r3', 'r1'], reason: 'the selection left it');
      final first = changed(on(data).commitText('r2', 'text', 'x')).data;
      expect(after(first, {'r2'}), before);
      expect(after(first, {}), ['r0', 'r3', 'r1', 'r2']);
      expect(after(first, {'r2'}, 'nothing'), ['r2']);
    });

    test('several, side by side, while others move', () {
      var next = changed(
        on(data).paste(
          [
            ['z'],
            ['zz'],
          ],
          records: ['r0', 'r3'],
          fields: ['text'],
        ),
      ).data;
      expect(after(next, {'r0', 'r3'}), before);
      // What they followed is gone: they are after what came before that.
      next = changed(on(next).deleteRecords({'r2'})).data;
      expect(after(next, {'r0', 'r3'}), ['r0', 'r3', 'r1']);
      expect(after(next, {'r2', 'r3'}), ['r3', 'r1']);
    });

    test('a new record is always shown: after the one it was put after, or last', () {
      final last = changed(on(data).addRecord());
      expect(after(last.data, {...last.records}, 'b'), ['r0', last.records.single]);
      final beside = changed(on(data).addRecord(after: 'r0'));
      expect(after(beside.data, {...beside.records}), ['r2', 'r0', beside.records.single, 'r3', 'r1']);
      final copies = changed(on(data).duplicateRecords({'r1', 'r2'}));
      expect(after(copies.data, {...copies.records}), ['r2', ...copies.records, 'r0', 'r3', 'r1']);
    });
  });

  test("cards are grouped in the choices' order, the rest last", () {
    final data = boxes['choice']!;
    final view = data.view('v')!.copyWith(group: ('choice',));
    final groups = groupedRecords(data, view, ['odd', 'lamp', 'blank', 'saw', 'kept'])!;
    expect(
      [for (final group in groups) (group.choice?.name, group.records.join(' '))],
      [('Saw', 'saw'), ('Lamp', 'lamp'), (null, 'odd blank kept')],
    );
    expect(groupedRecords(data, data.view('v')!, ['saw']), isNull);
    expect(groupedRecords(data, view.copyWith(group: ('text',)), ['saw']), isNull);
  });

  test('a view shows its listed fields first, then the others', () {
    final data = box(
      {},
      view: {
        'fields': [
          {'id': 'number', 'width': 90},
          {'id': 'gone'},
          {'id': 'text', 'hidden': true},
        ],
      },
    );
    final view = data.view('v')!;
    List<String> ids(bool hidden) => [for (final (field, _) in data.fieldsIn(view, withHidden: hidden)) field.id];
    expect(ids(false).take(3), ['number', 'longText', 'date']);
    expect(ids(false), isNot(contains('text')));
    expect(ids(true).take(3), ['number', 'text', 'longText']);
    expect(ids(true), hasLength(9));
  });
}
