// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_box_collection/src/model/json_value.dart';
import 'package:noted_core/noted_core.dart';

import 'model_test_support.dart';

void main() {
  test('a box comes back as it was stored, unknown keys at every level included', () {
    const stored = {
      'v': 1,
      'fields': [
        {'id': 'a', 'name': 'Tool', 'type': 'text', 'x1': 1},
        {
          'id': 'b',
          'name': 'Kind',
          'type': 'choices',
          'unit': 'W',
          'options': [
            {'id': 'o', 'name': 'Saw', 'x2': 2},
          ],
        },
        {'id': 'p', 'name': 'Page', 'type': 'page'},
        {'id': 'f', 'name': 'Stars', 'type': 'rating', 'max': 5},
      ],
      'records': [
        {
          'id': 'r',
          'made': '2026-01-01T00:00:00Z',
          'changed': '2026-01-02T00:00:00Z',
          'values': {
            'a': {'text': 'kept', 'x3': 3},
            'b': ['o'],
            'p': {'page': pageA, 'title': 'Home', 'x4': 4},
            'f': 4,
            'gone': null,
          },
          'x5': 5,
        },
        {'id': 's'},
      ],
      'views': [
        {
          'id': 'v',
          'name': 'Later',
          'kind': 'calendar',
          'fields': [
            {'id': 'a', 'width': 180.5, 'x6': 6},
            {'id': 'b', 'hidden': true},
          ],
          'sort': [
            {'field': 'a', 'desc': true, 'x7': 7},
          ],
          'filter': {
            'match': 'most',
            'rules': [
              {
                'field': 'a',
                'op': 'soundsLike',
                'value': {
                  'q': [1],
                },
                'x8': 8,
              },
            ],
            'x9': 9,
          },
          'group': 'b',
          'x10': 10,
        },
      ],
      'x11': {
        'deep': [null],
      },
    };
    final data = decoded(stored);
    expect(jsonOf(data), stored);
    expect(decoded(jsonOf(data)), data);
    // An edit beside them keeps them too.
    final next = changed(on(data).commitText('s', 'a', 'x')).data;
    final json = jsonOf(next);
    ((json['records']! as List)[1] as Map).clear();
    expect(json, {
      ...stored,
      'records': [(stored['records']! as List)[0], <String, Object?>{}],
    });
  });

  test('random boxes come back equal, and their bytes are counted exactly', () {
    for (var seed = 0; seed < 200; seed++) {
      final data = RandomCollections(Random(seed)).data();
      expect(decoded(jsonOf(data)), data, reason: 'seed $seed');
      expect(data.bytes, utf8.encode(jsonEncode(codec.encode(data))).length, reason: 'seed $seed');
    }
    expect(codec.create().bytes, jsonEncode(codec.encode(codec.create())).length);
  });

  test('jsonBytes counts what jsonEncode writes', () {
    for (final value in [
      null, true, false, 0, -1.5, 1e21, 1e-7, '', 'é🙂"\\\n\u0001\ud800', <Object?>[], [1], [1, 'a', null], //
      <String, Object?>{},
      {'a': 1},
      {
        'é"': [],
        'b': {'c': false},
      },
    ]) {
      expect(jsonBytes(value), utf8.encode(jsonEncode(value)).length, reason: '$value');
    }
  });

  test('two boxes that differ anywhere are not equal', () {
    final data = RandomCollections(Random(3)).data();
    void differs(void Function(Map<String, Object?> json) change) {
      final json = jsonOf(data);
      change(json);
      expect(decoded(json) == data, isFalse, reason: '$change');
    }

    Map<String, Object?> first(Map<String, Object?> json, String list) =>
        (json[list]! as List).first as Map<String, Object?>;
    differs((json) => json['z'] = 1);
    differs((json) => first(json, 'fields')['name'] = 'Other');
    differs((json) => first(json, 'fields')['z'] = 1);
    differs((json) => first(json, 'records')['z'] = 1);
    differs((json) => first(json, 'records')['values'] = {'text': 'other one'});
    differs((json) => first(json, 'views')['group'] = 'z');
    differs((json) => first(json, 'views')['fields'] = <Object?>[]);
  });

  test("data that can't be written back as it was isn't read", () {
    Map<String, Object?> withPart(String list, Object? item) => {
      'v': 1,
      list: [item],
    };
    const field = {'id': 'a', 'name': 'A', 'type': 'text'};
    const view = {'id': 'v', 'name': 'V', 'kind': 'table'};
    for (final bad in <Object?>[
      null,
      [],
      {'v': 2},
      {'fields': <Object?>[]},
      {'v': 1, 'fields': {}},
      withPart('fields', 'text'),
      withPart('fields', {'name': 'A', 'type': 'text'}),
      withPart('fields', {...field, 'name': 3}),
      withPart('fields', {...field, 'type': null}),
      withPart('fields', {
        ...field,
        'options': [1],
      }),
      withPart('fields', {
        ...field,
        'options': [
          {'id': 'o', 'name': 'x'},
          {'id': 'o', 'name': 'y'},
        ],
      }),
      {
        'v': 1,
        'fields': [field, field],
      },
      withPart('records', 7),
      withPart('records', {'made': stamp}),
      withPart('records', {
        'id': 'r',
        'values': [1],
      }),
      {
        'v': 1,
        'records': [
          {'id': 'r'},
          {'id': 'r'},
        ],
      },
      withPart('views', 'table'),
      {
        'v': 1,
        'views': [view, view],
      },
      withPart('views', {
        ...view,
        'fields': [
          {'id': 'a', 'width': 'wide'},
        ],
      }),
      withPart('views', {
        ...view,
        'fields': [
          {'id': 'a'},
          {'id': 'a'},
        ],
      }),
      withPart('views', {...view, 'filter': []}),
      withPart('views', {
        ...view,
        'sort': [
          {'desc': true},
        ],
      }),
    ]) {
      expect(() => decoded(bad), throwsFormatException, reason: '$bad');
    }
    expect(() => codec.decode({'v': 1, 'x': double.infinity}, 1), throwsFormatException);
  });

  test("a value of another shape than its field's type shows ? and stays", () {
    const odd = <String, List<Object?>>{
      'text': [1, true, null, <String, Object?>{}, <Object?>[]],
      'number': ['12', true, null],
      'date': ['2026-02-30', '24.12.2026', 20261224],
      'checkbox': ['yes', 1],
      'choice': [
        'gone',
        ['saw'],
      ],
      'choices': [
        'saw',
        ['saw', 'gone'],
        [1],
      ],
      'url': [1],
      'page': [
        'noted:page/$pageA',
        {'page': 'x', 'title': ''},
        {'page': pageA, 'title': 3},
      ],
    };
    odd.forEach((type, values) {
      for (final value in values) {
        final data = box({
          'r': {type: value},
        });
        final cell = cellAt(data, 'r', type);
        expect(cell, isA<UnreadableCell>(), reason: '$type: $value');
        expect(cell.text, '?');
        expect(jsonOf(data), jsonOf(decoded(jsonOf(data))));
        expect((jsonOf(data)['records']! as List).single, containsPair('values', {type: value}));
      }
    });
    // Every type reads a kept text.
    for (final type in CollectionFieldType.values) {
      final data = box({
        'r': {
          type.name: {'text': 'about 12'},
        },
      });
      expect(cellAt(data, 'r', type.name), isA<KeptCell>());
      expect(textAt(data, 'r', type.name), 'about 12');
    }
  });

  test('a box with fields and no view shows one table, written with the next edit', () {
    final data = decoded({
      'v': 1,
      'fields': [
        {'id': '000001', 'name': 'A', 'type': 'text'},
      ],
      'records': [
        {'id': 'r'},
      ],
    });
    expect(data.views, isEmpty);
    expect(data.shownViews.single.kind, CollectionViewKind.table);
    expect(data.shownViews.single.id, '000002', reason: 'the same on every device, and free');
    expect(jsonOf(data)['views'], isEmpty);
    final next = changed(on(data).commitText('r', '000001', 'x'));
    expect(next.data.views, data.shownViews);
    expect(next.undo.applyTo(next.data).$1, data);
    // A change of the view itself finds it.
    final wide = changed(on(data).setWidth('000002', '000001', 90)).data;
    expect(wide.views.single.fields.single.width, 90);
    expect(refusalOf(on(data).deleteView('000002')), CollectionRefusalReason.lastView);
    expect(codec.create().shownViews, isEmpty);
  });

  test('the time of change is left out while it is the time it was made', () {
    final data = decoded({
      'v': 1,
      'records': [
        {'id': 'r', 'made': stamp, 'changed': stamp},
      ],
    });
    expect(data.records.single.changed, isNull);
    expect((jsonOf(data)['records']! as List).single, {'id': 'r', 'made': stamp});
  });

  test('only a new box is empty', () {
    expect(codec.isEmpty(codec.create()), isTrue);
    for (final part in [
      {
        'fields': [
          {'id': 'a', 'name': 'A', 'type': 'text'},
        ],
      },
      {
        'records': [
          {'id': 'r'},
        ],
      },
      {
        'views': [
          {'id': 'v', 'name': 'V', 'kind': 'table'},
        ],
      },
      {'later': 1},
    ]) {
      expect(codec.isEmpty(decoded({'v': 1, ...part})), isFalse, reason: '$part');
    }
  });

  test('the codec: its id, its size, no merge and nothing for an AI', () {
    expect(codec.typeId, 'noted.collection');
    expect(codec.dataVersion, 1);
    expect(codec.sizing, BoxSizing.fixed);
    final data = box({});
    expect(codec.merge(data, data, data), isA<Conflicted<CollectionData>>());
    final seen = codec.aiExposure(
      box({
        'r': {'text': 'secret'},
      }),
    );
    expect(seen, isA<AiPlaceholder>());
    expect((seen as AiPlaceholder).label, 'Collection box');
  });
}
