// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'collection_data.dart';
import 'collection_snapshot.dart';
import 'json_value.dart';

/// The data side of the Collection box (`noted.collection`).
final class CollectionCodec extends BoxCodec<CollectionData> {
  const CollectionCodec();

  static const String id = 'noted.collection';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and scrolls inside (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  CollectionData create() => CollectionData();

  /// Throws a [FormatException] for data this version can't write back as it
  /// was, so the box shows its snapshot and its data isn't touched.
  @override
  CollectionData decode(Object? json, int storedVersion) => _box(json);

  @override
  Object? encode(CollectionData data) => {
    'v': 1,
    'fields': [for (final field in data.fields) field.toJson()],
    'records': [for (final record in data.records) record.toJson()],
    'views': [for (final view in data.views) view.toJson()],
    ...data.extra,
  };

  @override
  String snapshotText(CollectionData data) => collectionSnapshot(data);

  /// Only a box as [create] gives it.
  @override
  bool isEmpty(CollectionData data) =>
      data.fields.isEmpty && data.records.isEmpty && data.views.isEmpty && data.extra.isEmpty;

  /// No values: reading a collection over MCP is a later step.
  @override
  AiExposure aiExposure(CollectionData data) => const AiPlaceholder('Collection box');
}

Never _bad(String message) => throw FormatException(message);

CollectionData _box(Object? json) {
  if (json is! Map) _bad('A Collection box holds an object.');
  if (json['v'] != 1) _bad('Not a version 1 collection.');
  return CollectionData(
    fields: _items(json['fields'], _field, (field) => field.id),
    records: _items(json['records'], _record, (record) => record.id),
    views: _items(json['views'], _view, (view) => view.id),
    extra: freezeJsonMap(json, const {'v', 'fields', 'records', 'views'}),
  );
}

/// A list of objects, each read by [read]; none when it isn't there. A repeated
/// [id] can't be told apart, so it isn't read.
List<T> _items<T>(Object? json, T Function(Map<Object?, Object?> json) read, [String Function(T item)? id]) {
  if (json == null) return const [];
  if (json is! List) _bad('Not a list.');
  final ids = <String>{};
  return List.unmodifiable([
    for (final item in json)
      if (item is Map)
        switch (read(item)) {
          final read when id == null || ids.add(id(read)) => read,
          _ => _bad('An id is there twice.'),
        }
      else
        _bad('Not an object.'),
  ]);
}

String _text(Object? json) => json is String ? json : _bad('Not a text.');

String? _textOrNone(Object? json) => json == null ? null : _text(json);

bool _flag(Object? json) => switch (json) {
  null => false,
  final bool flag => flag,
  _ => _bad('Not on or off.'),
};

CollectionField _field(Map<Object?, Object?> json) => CollectionField(
  id: _text(json['id']),
  name: _text(json['name']),
  typeName: _text(json['type']),
  unit: _textOrNone(json['unit']),
  choices: _items(
    json['options'],
    (json) => CollectionChoice(
      id: _text(json['id']),
      name: _text(json['name']),
      extra: freezeJsonMap(json, const {'id', 'name'}),
    ),
    (choice) => choice.id,
  ),
  extra: freezeJsonMap(json, const {'id', 'name', 'type', 'unit', 'options'}),
);

CollectionRecord _record(Map<Object?, Object?> json) {
  final values = json['values'] ?? const <String, Object?>{};
  if (values is! Map) _bad('Values are an object.');
  return CollectionRecord(
    id: _text(json['id']),
    made: _textOrNone(json['made']),
    changed: _textOrNone(json['changed']),
    values: freezeJsonMap(values),
    extra: freezeJsonMap(json, const {'id', 'made', 'changed', 'values'}),
  );
}

CollectionView _view(Map<Object?, Object?> json) => CollectionView(
  id: _text(json['id']),
  name: _text(json['name']),
  kindName: _text(json['kind']),
  fields: _items(json['fields'], _viewField, (field) => field.id),
  sort: _items(
    json['sort'],
    (json) => CollectionSort(
      _text(json['field']),
      descending: _flag(json['desc']),
      extra: freezeJsonMap(json, const {'field', 'desc'}),
    ),
  ),
  filter: switch (json['filter']) {
    null => null,
    final Map<Object?, Object?> filter => _filter(filter),
    _ => _bad('Not a filter.'),
  },
  group: _textOrNone(json['group']),
  extra: freezeJsonMap(json, const {'id', 'name', 'kind', 'fields', 'sort', 'filter', 'group'}),
);

ViewField _viewField(Map<Object?, Object?> json) {
  final width = json['width'];
  if (width != null && (width is! num || !width.isFinite || width < 0)) _bad('Not a column width.');
  return ViewField(
    _text(json['id']),
    width: (width as num?)?.toDouble(),
    hidden: _flag(json['hidden']),
    extra: freezeJsonMap(json, const {'id', 'width', 'hidden'}),
  );
}

CollectionFilter _filter(Map<Object?, Object?> json) => CollectionFilter(
  match: _textOrNone(json['match']) ?? CollectionFilter.matchAll,
  rules: _items(
    json['rules'],
    (json) => CollectionRule(
      _text(json['field']),
      _text(json['op']),
      value: freezeJson(json['value']),
      extra: freezeJsonMap(json, const {'field', 'op', 'value'}),
    ),
  ),
  extra: freezeJsonMap(json, const {'match', 'rules'}),
);
