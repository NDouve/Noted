// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show newId;

import 'collection_names.dart';
import 'json_value.dart';

/// The types of a field.
enum CollectionFieldType {
  text('Text'),
  longText('Long text'),
  number('Number'),
  date('Date'),
  checkbox('Checkbox'),
  choice('Choice'),
  choices('Several choices'),
  url('Web address'),
  page('Page');

  const CollectionFieldType(this.label);

  final String label;

  static final Map<String, CollectionFieldType> _byName = values.asNameMap();

  bool get isText => this == text || this == longText;
  bool get hasChoices => this == choice || this == choices;
}

/// One choice of a field.
final class CollectionChoice {
  const CollectionChoice({required this.id, required this.name, this.extra = const {}});

  final String id;

  /// Unique in its field without case.
  final String name;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  CollectionChoice renamed(String name) => CollectionChoice(id: id, name: name, extra: extra);

  Map<String, Object?> toJson() => {'id': id, 'name': name, ...extra};

  @override
  bool operator ==(Object other) =>
      other is CollectionChoice && other.id == id && other.name == name && jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, name);
}

/// One field of the records.
final class CollectionField {
  CollectionField({
    required this.id,
    required this.name,
    required this.typeName,
    this.unit,
    this.choices = const [],
    this.extra = const {},
  });

  CollectionField.of(
    CollectionFieldType type, {
    required this.id,
    required this.name,
    this.unit,
    this.choices = const [],
  }) : typeName = type.name,
       extra = const {};

  final String id;

  /// Unique in its box without case.
  final String name;

  /// The type as stored; one this version doesn't know is kept.
  final String typeName;

  /// What a number counts. It stays when the type changes, so changing it back
  /// finds it again.
  final String? unit;

  /// The choices, in their order. They stay when the type changes.
  final List<CollectionChoice> choices;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  /// Null for a type this version doesn't know.
  CollectionFieldType? get type => CollectionFieldType._byName[typeName];

  /// The name, with a number's unit: `Power (W)`.
  String get heading => type == CollectionFieldType.number && unit != null ? '$name ($unit)' : name;

  late final Map<String, int> _places = {for (final (i, choice) in choices.indexed) choice.id: i};

  CollectionChoice? choice(String id) => switch (_places[id]) {
    null => null,
    final at => choices[at],
  };

  /// The place of a choice in the field's order, or -1.
  int choicePlace(String id) => _places[id] ?? -1;

  /// The choice called [name], whatever its case.
  CollectionChoice? choiceNamed(String name) => _byName[foldCase(name.trim())];

  late final Map<String, CollectionChoice> _byName = {
    for (final choice in choices.reversed) foldCase(choice.name): choice,
  };

  /// A null leaves a part as it is; the [unit] is wrapped, because it can be
  /// set to none.
  CollectionField copyWith({String? name, String? typeName, (String?,)? unit, List<CollectionChoice>? choices}) =>
      CollectionField(
        id: id,
        name: name ?? this.name,
        typeName: typeName ?? this.typeName,
        unit: unit == null ? this.unit : unit.$1,
        choices: choices ?? this.choices,
        extra: extra,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'type': typeName,
    'unit': ?unit,
    if (choices.isNotEmpty) 'options': [for (final choice in choices) choice.toJson()],
    ...extra,
  };

  late final int bytes = jsonBytes(toJson());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CollectionField &&
          other.id == id &&
          other.name == name &&
          other.typeName == typeName &&
          other.unit == unit &&
          _sameList(other.choices, choices) &&
          jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, name, typeName, unit, choices.length);
}

/// One record: its values by field id, as stored.
final class CollectionRecord {
  CollectionRecord({required this.id, this.made, String? changed, this.values = const {}, this.extra = const {}})
    : changed = changed == made ? null : changed;

  final String id;

  /// When it was made: `2026-12-24T10:00:00Z`.
  final String? made;

  /// When a value was last changed; null while it is as it was made.
  final String? changed;

  /// The stored values by field id, frozen JSON; no key for a blank. What a
  /// value is depends on its field: `cellOf` reads it. Values without a field
  /// are kept.
  final Map<String, Object?> values;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  CollectionRecord withValues(Map<String, Object?> values, String? changed) =>
      CollectionRecord(id: id, made: made, changed: changed, values: values, extra: extra);

  Map<String, Object?> toJson() => {
    'id': id,
    'made': ?made,
    'changed': ?changed,
    if (values.isNotEmpty) 'values': values,
    ...extra,
  };

  /// How many records were measured, all boxes together, for the tests that
  /// count work.
  static int measured = 0;

  /// The UTF-8 bytes of the stored record.
  late final int bytes = () {
    measured++;
    return jsonBytes(toJson());
  }();

  /// [bytes] without the time of the last change.
  int get contentBytes => changed == null ? bytes : bytes - 11 - jsonTextBytes(changed!); // `,"changed":`

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CollectionRecord &&
          other.id == id &&
          other.made == made &&
          other.changed == changed &&
          jsonEquals(other.values, values) &&
          jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, made, changed, values.length);
}

/// How a view shows the records.
enum CollectionViewKind {
  table('Table'),
  cards('Cards'),
  form('Form');

  const CollectionViewKind(this.label);

  final String label;
}

/// A field's place in a view.
final class ViewField {
  const ViewField(this.id, {this.width, this.hidden = false, this.extra = const {}});

  /// The field's id.
  final String id;

  /// The width of its column, in page units; null for the default.
  final double? width;
  final bool hidden;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  ViewField copyWith({(double?,)? width, bool? hidden}) =>
      ViewField(id, width: width == null ? this.width : width.$1, hidden: hidden ?? this.hidden, extra: extra);

  Map<String, Object?> toJson() => {
    'id': id,
    if (width != null) 'width': jsonNumber(width!),
    if (hidden) 'hidden': true,
    ...extra,
  };

  @override
  bool operator ==(Object other) =>
      other is ViewField &&
      other.id == id &&
      other.width == width &&
      other.hidden == hidden &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, width, hidden);
}

/// One field a view sorts by.
final class CollectionSort {
  const CollectionSort(this.field, {this.descending = false, this.extra = const {}});

  /// The field's id.
  final String field;
  final bool descending;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  Map<String, Object?> toJson() => {'field': field, if (descending) 'desc': true, ...extra};

  @override
  bool operator ==(Object other) =>
      other is CollectionSort &&
      other.field == field &&
      other.descending == descending &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(field, descending);
}

/// One rule of a filter. `ruleProblem` says why one is ignored.
final class CollectionRule {
  const CollectionRule(this.field, this.op, {this.value, this.extra = const {}});

  /// The field's id.
  final String field;

  /// The stored name of its operator; one this version doesn't know is kept.
  final String op;

  /// What the operator compares with, frozen JSON: a text, a number, an ISO
  /// date, a number of days or a list of choice ids. Null for none.
  final Object? value;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  CollectionRule withValue(Object? value) => CollectionRule(field, op, value: value, extra: extra);

  Map<String, Object?> toJson() => {'field': field, 'op': op, 'value': ?value, ...extra};

  @override
  bool operator ==(Object other) =>
      other is CollectionRule &&
      other.field == field &&
      other.op == op &&
      jsonEquals(other.value, value) &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(field, op, jsonHash(value));
}

/// A view's filter.
final class CollectionFilter {
  const CollectionFilter({this.match = matchAll, this.rules = const [], this.extra = const {}});

  static const String matchAll = 'all';
  static const String matchAny = 'any';

  /// [matchAll] or [matchAny]; any other is kept, and matches all.
  final String match;
  final List<CollectionRule> rules;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  CollectionFilter withRules(List<CollectionRule> rules) =>
      CollectionFilter(match: match, rules: List.unmodifiable(rules), extra: extra);

  Map<String, Object?> toJson() => {
    'match': match,
    'rules': [for (final rule in rules) rule.toJson()],
    ...extra,
  };

  @override
  bool operator ==(Object other) =>
      other is CollectionFilter &&
      other.match == match &&
      _sameList(other.rules, rules) &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(match, Object.hashAll(rules));
}

/// One way to show the records. It never changes them.
final class CollectionView {
  CollectionView({
    required this.id,
    required this.name,
    required this.kindName,
    this.fields = const [],
    this.sort = const [],
    this.filter,
    this.group,
    this.extra = const {},
  });

  CollectionView.of(
    CollectionViewKind kind, {
    required this.id,
    required this.name,
    this.fields = const [],
    this.sort = const [],
    this.filter,
    this.group,
  }) : kindName = kind.name,
       extra = const {};

  final String id;

  /// Unique in its box without case.
  final String name;

  /// The kind as stored; one this version doesn't know is kept.
  final String kindName;

  /// The fields that have a place here. Those of the box that aren't listed
  /// come after them: `CollectionData.fieldsIn`.
  final List<ViewField> fields;

  final List<CollectionSort> sort;
  final CollectionFilter? filter;

  /// The id of the choice field that groups the cards.
  final String? group;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  /// A kind this version doesn't know shows as a table.
  CollectionViewKind get kind => CollectionViewKind.values.asNameMap()[kindName] ?? CollectionViewKind.table;

  ViewField? fieldOf(String id) {
    for (final field in fields) {
      if (field.id == id) return field;
    }
    return null;
  }

  /// A null leaves a part as it is; the parts that can be set to none are
  /// wrapped.
  CollectionView copyWith({
    String? name,
    List<ViewField>? fields,
    List<CollectionSort>? sort,
    (CollectionFilter?,)? filter,
    (String?,)? group,
  }) => CollectionView(
    id: id,
    name: name ?? this.name,
    kindName: kindName,
    fields: fields ?? this.fields,
    sort: sort ?? this.sort,
    filter: filter == null ? this.filter : filter.$1,
    group: group == null ? this.group : group.$1,
    extra: extra,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kindName,
    if (fields.isNotEmpty) 'fields': [for (final field in fields) field.toJson()],
    if (sort.isNotEmpty) 'sort': [for (final sort in sort) sort.toJson()],
    'filter': ?filter?.toJson(),
    'group': ?group,
    ...extra,
  };

  late final int bytes = jsonBytes(toJson());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CollectionView &&
          other.id == id &&
          other.name == name &&
          other.kindName == kindName &&
          _sameList(other.fields, fields) &&
          _sameList(other.sort, sort) &&
          other.filter == filter &&
          other.group == group &&
          jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, name, kindName, fields.length, sort.length, group);
}

/// The content of a Collection box. It never changes; a changed copy shares
/// every record it can.
final class CollectionData {
  CollectionData({this.fields = const [], this.records = const [], this.views = const [], this.extra = const {}});

  /// The first one names the record.
  final List<CollectionField> fields;

  /// In saved order.
  final List<CollectionRecord> records;

  /// As stored. [shownViews] is what the box shows.
  final List<CollectionView> views;

  /// Keys this version doesn't know.
  final Map<String, Object?> extra;

  CollectionData withFields(List<CollectionField> fields) =>
      CollectionData(fields: List.unmodifiable(fields), records: records, views: views, extra: extra)
        .._sharedPlaces = _sharedPlaces;

  CollectionData withViews(List<CollectionView> views) =>
      CollectionData(fields: fields, records: records, views: List.unmodifiable(views), extra: extra)
        .._sharedPlaces = _sharedPlaces;

  CollectionData withRecords(List<CollectionRecord> records) =>
      CollectionData(fields: fields, records: List.unmodifiable(records), views: views, extra: extra);

  /// [records] are the same ones in the same places, some with other content.
  CollectionData withChangedRecords(List<CollectionRecord> records) =>
      withRecords(records).._sharedPlaces = _sharedPlaces;

  /// The views, or the table a box with fields and none shows. The next edit
  /// writes it.
  late final List<CollectionView> shownViews = views.isNotEmpty || fields.isEmpty
      ? views
      : List.unmodifiable([CollectionView.of(CollectionViewKind.table, id: _freeViewId(), name: 'Table')]);

  // The same on every device, so two that write it agree.
  String _freeViewId() {
    final taken = _storedIds;
    var n = 1;
    while (taken.contains(n.toRadixString(16).padLeft(6, '0'))) {
      n++;
    }
    return n.toRadixString(16).padLeft(6, '0');
  }

  /// Every id of a field, a choice or a view, and of the values whose field is
  /// gone.
  Set<String> get usedIds => {..._storedIds, for (final view in shownViews) view.id};

  Set<String> get _storedIds => {
    for (final field in fields) ...[field.id, for (final choice in field.choices) choice.id],
    for (final view in views) ...[view.id, for (final field in view.fields) field.id],
    for (final record in records) ...record.values.keys,
  };

  CollectionField? field(String id) {
    for (final field in fields) {
      if (field.id == id) return field;
    }
    return null;
  }

  CollectionView? view(String id) {
    for (final view in shownViews) {
      if (view.id == id) return view;
    }
    return null;
  }

  CollectionRecord? record(String id) => switch (_places[id]) {
    null => null,
    final at => records[at],
  };

  /// The place of a record in the saved order, or -1.
  int placeOf(String id) => _places[id] ?? -1;

  Map<String, int>? _sharedPlaces;
  Map<String, int> get _places => _sharedPlaces ??= {for (final (i, record) in records.indexed) record.id: i};

  /// The fields of the box in the order [view] shows them, the hidden ones
  /// only [withHidden]. Every field has its [ViewField], stored or not.
  List<(CollectionField, ViewField)> fieldsIn(CollectionView view, {bool withHidden = false}) {
    final listed = <String>{};
    return [
      for (final place in view.fields)
        if (field(place.id) case final field? when listed.add(place.id))
          if (withHidden || !place.hidden) (field, place),
      for (final field in fields)
        if (!listed.contains(field.id)) (field, ViewField(field.id)),
    ];
  }

  // {"v":1,"fields":[],"records":[],"views":[]}
  static const int _frameBytes = 43;

  late final int _rest = () {
    int list(Iterable<int> items) => items.fold(0, (sum, bytes) => sum + bytes + 1) - (items.isEmpty ? 0 : 1);
    return _frameBytes +
        list(fields.map((field) => field.bytes)) +
        list(views.map((view) => view.bytes)) +
        (extra.isEmpty ? 0 : jsonBytes(extra) - 1) +
        (records.isEmpty ? 0 : records.length - 1);
  }();

  /// The UTF-8 bytes of the encoded data. Only what is new since the last
  /// count is measured.
  late final int bytes = records.fold(_rest, (sum, record) => sum + record.bytes);

  /// [bytes] without the records' times of change, which an edit adds to a
  /// record that doesn't grow.
  late final int contentBytes = records.fold(_rest, (sum, record) => sum + record.contentBytes);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CollectionData &&
          _sameList(other.fields, fields) &&
          _sameList(other.records, records) &&
          _sameList(other.views, views) &&
          jsonEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(fields.length, records.length, views.length, records.firstOrNull);
}

bool _sameList<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Makes the ids of new fields, choices and views: 6 hex digits, unique in the
/// box.
final class ShortIds {
  ShortIds(CollectionData data) : _taken = data.usedIds;

  final Set<String> _taken;

  String next() {
    while (true) {
      final id = newId().substring(0, 6);
      if (_taken.add(id)) return id;
    }
  }
}
