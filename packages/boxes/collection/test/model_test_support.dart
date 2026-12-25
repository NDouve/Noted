// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:noted_box_collection/collection_model.dart';

const CollectionCodec codec = CollectionCodec();

/// The box stored as [json], through the text it is saved as.
CollectionData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored JSON of [data], its own copy.
Map<String, Object?> jsonOf(CollectionData data) => jsonDecode(jsonEncode(codec.encode(data))) as Map<String, Object?>;

final DateTime now = DateTime.utc(2026, 12, 24, 10);
const String stamp = '2026-12-24T10:00:00Z';

CollectionCommands on(CollectionData data, {CollectionLimits limits = const CollectionLimits()}) =>
    CollectionCommands(data, limits: limits, clock: () => now);

/// The changed box of [outcome].
CollectionChanged changed(CollectionOutcome outcome) => switch (outcome) {
  final CollectionChanged changed => changed,
  CollectionUnchanged() => throw StateError('Nothing changed.'),
  CollectionRefused(:final reason) => throw StateError('Refused: $reason'),
};

/// Why [outcome] was refused; null when it wasn't.
CollectionRefusalReason? refusalOf(CollectionOutcome outcome) => outcome is CollectionRefused ? outcome.reason : null;

/// Page ids for page values.
const String pageA = '00000000000000aa';
const String pageB = '00000000000000bb';

/// A field of every type; its id is the type's name. The choice fields have
/// Saw (`saw`), Drill (`drill`) and Lamp (`lamp`).
List<Object?> get fieldsJson => [
  for (final type in CollectionFieldType.values)
    {
      'id': type.name,
      'name': 'The ${type.name}',
      'type': type.name,
      if (type == CollectionFieldType.number) 'unit': 'W',
      if (type.hasChoices)
        'options': [
          {'id': 'saw', 'name': 'Saw'},
          {'id': 'drill', 'name': 'Drill'},
          {'id': 'lamp', 'name': 'Lamp'},
        ],
    },
];

/// A box with [fieldsJson], a table view `v` and [records]: values by record
/// id.
CollectionData box(
  Map<String, Map<String, Object?>> records, {
  Map<String, Object?> view = const {},
  List<Object?>? fields,
}) => decoded({
  'v': 1,
  'fields': fields ?? fieldsJson,
  'records': [
    for (final MapEntry(key: id, :value) in records.entries)
      {'id': id, 'made': '2026-01-01T00:00:00Z', 'values': value},
  ],
  'views': [
    {'id': 'v', 'name': 'Table', 'kind': 'table', ...view},
  ],
});

CollectionField fieldOf(CollectionData data, String id) => data.field(id)!;

CollectionCell cellAt(CollectionData data, String record, String field) =>
    cellOf(data.field(field)!, data.record(record)!);

String textAt(CollectionData data, String record, String field) => cellAt(data, record, field).text;

List<String> idsOf(CollectionData data) => [for (final record in data.records) record.id];

/// A value of every kind, one per type, and kept, foreign and unreadable ones.
const Map<String, List<Object?>> valuesByType = {
  'text': ['Jigsaw', 'a\nb', '12', 'é"\\\t', '🙂', 'Saw; Drill'],
  'longText': ['one\r\ntwo', 'x', '2026-12-24'],
  'number': [0, -1.5, 12, 1e-7, 123456789012345, 1e21],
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
    {'page': pageB, 'title': '', 'later': 1},
  ],
};

const List<Object?> oddValues = [
  {'text': 'about 12'},
  {
    'text': 'kept',
    'later': [1],
  },
  {'odd': true},
  ['gone'],
  null,
];

/// Boxes drawn from [random], with unknown keys at every level.
final class RandomCollections {
  RandomCollections(this.random);

  final Random random;

  T pick<T>(List<T> of) => of[random.nextInt(of.length)];
  bool get rarely => random.nextInt(5) == 0;

  Object? valueFor(String type) => rarely ? pick(oddValues) : pick(valuesByType[type]!);

  CollectionData data({int records = 12}) {
    Map<String, Object?> more() => rarely
        ? {
            'later': pick([
              1,
              null,
              {'a': []},
            ]),
          }
        : {};
    final types = [for (final type in CollectionFieldType.values) type.name];
    return decoded({
      'v': 1,
      'fields': [
        for (final field in fieldsJson) {...field! as Map<String, Object?>, ...more()},
        {'id': 'future', 'name': 'Future', 'type': 'rating', 'stars': 5},
      ],
      'records': [
        for (var i = 0; i < records; i++)
          {
            'id': 'r$i',
            'made': '2026-01-01T00:00:00Z',
            if (random.nextBool()) 'changed': '2026-02-0${1 + random.nextInt(9)}T00:00:00Z',
            'values': {
              for (final type in types)
                if (random.nextBool()) type: valueFor(type),
              if (rarely) 'future': 4,
              if (rarely) 'orphan': 'x',
            },
            ...more(),
          },
      ],
      'views': [
        for (final (i, kind) in ['table', 'cards', 'later'].indexed)
          {
            'id': 'v$i',
            'name': 'View $i',
            'kind': kind,
            'fields': [
              for (final type in [...types, 'orphan']..shuffle(random))
                if (random.nextInt(3) > 0)
                  {
                    'id': type,
                    if (random.nextBool()) 'width': 80 + random.nextInt(100),
                    if (rarely) 'hidden': true,
                    ...more(),
                  },
            ],
            if (random.nextBool())
              'sort': [
                {'field': pick(types), if (random.nextBool()) 'desc': true, ...more()},
              ],
            if (random.nextBool())
              'filter': {
                'match': pick(['all', 'any', 'most']),
                'rules': [
                  {
                    'field': 'choices',
                    'op': 'anyOf',
                    'value': ['saw', 'lamp'],
                    ...more(),
                  },
                  {
                    'field': 'choice',
                    'op': 'noneOf',
                    'value': ['saw'],
                  },
                  {
                    'field': pick(types),
                    'op': pick(['empty', 'later']),
                    ...more(),
                  },
                ],
                ...more(),
              },
            if (random.nextBool()) 'group': 'choice',
            ...more(),
          },
      ],
      ...more(),
    });
  }
}
