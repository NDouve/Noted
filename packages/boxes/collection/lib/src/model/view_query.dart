// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowDayOf, parseFlowDate;

import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_names.dart';

/// What a filter rule asks. Its [key] is what is stored.
enum CollectionOperator {
  contains('contains', 'contains'),
  notContains('notContains', "doesn't contain"),
  isText('is', 'is'),
  equal('eq', '='),
  notEqual('ne', '≠'),
  less('lt', '<'),
  atMost('le', '≤'),
  more('gt', '>'),
  atLeast('ge', '≥'),
  on('on', 'is on'),
  before('before', 'is before'),
  after('after', 'is after'),
  // A number follows, then "days".
  nextDays('nextDays', 'is in the next'),
  pastDays('pastDays', 'is in the past'),
  isOn('isOn', 'is on'),
  isOff('isOff', 'is off'),
  anyOf('anyOf', 'is any of'),
  allOf('allOf', 'has all of'),
  noneOf('noneOf', 'is none of'),
  empty('empty', 'is empty'),
  notEmpty('notEmpty', "isn't empty"),
  misfit('misfit', "doesn't fit the field");

  const CollectionOperator(this.key, this.label);

  final String key;
  final String label;

  static CollectionOperator? of(String key) {
    for (final operator in values) {
      if (operator.key == key) return operator;
    }
    return null;
  }

  /// Whether the rule needs no value.
  bool get isPlain => switch (this) {
    isOn || isOff || empty || notEmpty || misfit => true,
    _ => false,
  };

  /// The operators of a field's rules, in the order to offer them.
  static List<CollectionOperator> forType(CollectionFieldType type) => [
    ...switch (type) {
      CollectionFieldType.text ||
      CollectionFieldType.longText ||
      CollectionFieldType.url ||
      CollectionFieldType.page => const [contains, notContains, isText],
      CollectionFieldType.number => const [equal, notEqual, less, atMost, more, atLeast],
      CollectionFieldType.date => const [on, before, after, nextDays, pastDays],
      CollectionFieldType.checkbox => const [isOn, isOff],
      CollectionFieldType.choice => const [anyOf, noneOf],
      CollectionFieldType.choices => const [anyOf, allOf, noneOf],
    },
    empty,
    notEmpty,
    misfit,
  ];
}

/// Why a rule is ignored.
enum CollectionRuleProblem {
  fieldGone('Its field is gone.'),

  /// The operator, or the field's type, is from a newer version.
  unknown('It is from a newer version of Noted.'),

  /// The field has another type than the rule was made for.
  wrongType("It doesn't go with the field's type."),
  noValue('It has no value yet.');

  const CollectionRuleProblem(this.message);

  final String message;
}

/// Why [rule] is ignored; null when it isn't.
CollectionRuleProblem? ruleProblem(CollectionData data, CollectionRule rule) {
  final field = data.field(rule.field), operator = CollectionOperator.of(rule.op);
  if (field == null) return CollectionRuleProblem.fieldGone;
  final type = field.type;
  if (type == null || operator == null) return CollectionRuleProblem.unknown;
  if (!CollectionOperator.forType(type).contains(operator)) return CollectionRuleProblem.wrongType;
  return _testOf(field, operator, rule.value, 0) == null ? CollectionRuleProblem.noValue : null;
}

/// Whether what [view] shows changes with the day: a rule that isn't ignored
/// is about days from today.
bool isAboutToday(CollectionData data, CollectionView view) =>
    view.filter?.rules.any(
      (rule) =>
          (rule.op == CollectionOperator.nextDays.key || rule.op == CollectionOperator.pastDays.key) &&
          ruleProblem(data, rule) == null,
    ) ??
    false;

typedef _Test = bool Function(CollectionCell cell);

/// The test of one rule; null when [value] isn't one for it. A value that a
/// rule can't compare, a blank, a kept text or one that isn't read, is what
/// the rules with "not" ask for.
_Test? _testOf(CollectionField field, CollectionOperator operator, Object? value, int today) {
  _Test? text(bool Function(String text, String wanted) test, {bool or = false}) {
    if (value is! String || value.isEmpty) return null;
    final wanted = foldCase(value);
    return (cell) => switch (cell) {
      BlankCell() || UnreadableCell() => or,
      _ => test(foldCase(cell.text), wanted),
    };
  }

  _Test? number(bool Function(num number, num wanted) test, {bool or = false}) =>
      value is! num ? null : (cell) => cell is NumberCell ? test(cell.value, value) : or;

  _Test? date(bool Function(int order) test) => value is! String || parseFlowDate(value) == null
      ? null
      : (cell) => cell is DateCell && test(cell.text.compareTo(value));

  _Test? days(int sign) {
    if (value is! num || value < 0 || value > 1000000) return null;
    final end = today + sign * value.floor();
    return (cell) {
      final day = cell is DateCell ? parseFlowDate(cell.text)! : null;
      return day != null && (sign > 0 ? day >= today && day <= end : day <= today && day >= end);
    };
  }

  _Test? choices(bool Function(Set<String> has, Set<String> wanted) test) {
    final wanted = value is List ? {...value.whereType<String>().where((id) => field.choice(id) != null)} : <String>{};
    if (wanted.isEmpty) return null;
    return (cell) => test({
      if (cell is ChoicesCell)
        for (final choice in cell.choices) choice.id,
    }, wanted);
  }

  return switch (operator) {
    CollectionOperator.contains => text((text, wanted) => text.contains(wanted)),
    CollectionOperator.notContains => text((text, wanted) => !text.contains(wanted), or: true),
    CollectionOperator.isText => text((text, wanted) => text == wanted),
    CollectionOperator.equal => number((number, wanted) => number == wanted),
    CollectionOperator.notEqual => number((number, wanted) => number != wanted, or: true),
    CollectionOperator.less => number((number, wanted) => number < wanted),
    CollectionOperator.atMost => number((number, wanted) => number <= wanted),
    CollectionOperator.more => number((number, wanted) => number > wanted),
    CollectionOperator.atLeast => number((number, wanted) => number >= wanted),
    CollectionOperator.on => date((order) => order == 0),
    CollectionOperator.before => date((order) => order < 0),
    CollectionOperator.after => date((order) => order > 0),
    CollectionOperator.nextDays => days(1),
    CollectionOperator.pastDays => days(-1),
    CollectionOperator.isOn => (cell) => cell is CheckboxCell && cell.isOn,
    CollectionOperator.isOff => (cell) => cell is BlankCell || cell is CheckboxCell && !cell.isOn,
    CollectionOperator.anyOf => choices((has, wanted) => has.any(wanted.contains)),
    CollectionOperator.allOf => choices((has, wanted) => has.containsAll(wanted)),
    CollectionOperator.noneOf => choices((has, wanted) => !has.any(wanted.contains)),
    CollectionOperator.empty => (cell) => cell is BlankCell,
    CollectionOperator.notEmpty => (cell) => cell is! BlankCell,
    CollectionOperator.misfit => (cell) => cell is KeptCell || cell is UnreadableCell,
  };
}

/// The value of one record in a sorted field.
final class _SortKey implements Comparable<_SortKey> {
  _SortKey(CollectionField field, CollectionCell cell)
    : rank = switch (cell) {
        BlankCell() => 3,
        UnreadableCell() => 2,
        KeptCell() => 1,
        _ => 0,
      },
      number = switch (cell) {
        NumberCell(:final value) => value,
        CheckboxCell(:final isOn) => isOn ? 1 : 0,
        _ => 0,
      },
      places = cell is ChoicesCell ? [for (final choice in cell.choices) field.choicePlace(choice.id)] : const [],
      text = cell is TextCell || cell is KeptCell || cell is PageCell || cell is DateCell ? foldCase(cell.text) : '';

  final int rank;
  final num number;
  final List<int> places;
  final String text;

  @override
  int compareTo(_SortKey other) {
    final order = number.compareTo(other.number);
    if (order != 0) return order;
    for (var i = 0; i < places.length && i < other.places.length; i++) {
      if (places[i] != other.places[i]) return places[i] - other.places[i];
    }
    return places.length != other.places.length ? places.length - other.places.length : text.compareTo(other.text);
  }
}

/// The ids of the records that [view] shows, in its order: filtered, searched
/// for [search] in all fields without case, and sorted. [today] is for the
/// rules about days.
///
/// The [staying] records, those that are worked on, are shown whatever the
/// filter, the search and the sort say. Each stays after the record it
/// followed in [previous], what was shown before; a new one follows the record
/// before it in the saved order, or comes last.
List<String> shownRecords(
  CollectionData data,
  CollectionView view, {
  required DateTime today,
  String search = '',
  Set<String> staying = const {},
  List<String> previous = const [],
}) {
  final day = flowDayOf(today);
  final tests = <(CollectionField, _Test)>[];
  for (final rule in view.filter?.rules ?? const <CollectionRule>[]) {
    if (ruleProblem(data, rule) != null) continue;
    final field = data.field(rule.field)!;
    tests.add((field, _testOf(field, CollectionOperator.of(rule.op)!, rule.value, day)!));
  }
  final any = view.filter?.match == CollectionFilter.matchAny;
  final wanted = foldCase(search.trim());

  bool shows(CollectionRecord record) {
    bool passes((CollectionField, _Test) test) => test.$2(cellOf(test.$1, record));
    if (tests.isNotEmpty && !(any ? tests.any(passes) : tests.every(passes))) return false;
    return wanted.isEmpty || data.fields.any((field) => _contains(field, record, wanted));
  }

  final shown = [
    for (final record in data.records)
      if (!staying.contains(record.id) && shows(record)) record,
  ];
  final sorts = [
    for (final sort in view.sort)
      if (data.field(sort.field) case final field? when field.type != null) (field, sort.descending),
  ];
  final List<String> ids;
  if (sorts.isEmpty) {
    ids = [for (final record in shown) record.id];
  } else {
    final rows = [
      for (final (i, record) in shown.indexed)
        (at: i, id: record.id, keys: [for (final (field, _) in sorts) _SortKey(field, cellOf(field, record))]),
    ];
    rows.sort((a, b) {
      for (final (i, (_, descending)) in sorts.indexed) {
        final one = a.keys[i], other = b.keys[i];
        if (one.rank != other.rank) return one.rank - other.rank;
        final order = one.compareTo(other);
        if (order != 0) return descending ? -order : order;
      }
      return a.at - b.at;
    });
    ids = [for (final row in rows) row.id];
  }
  return staying.isEmpty ? ids : _withStaying(data, ids, staying, previous);
}

/// The saved values are looked at only as far as the first that has [wanted].
bool _contains(CollectionField field, CollectionRecord record, String wanted) {
  if (!record.values.containsKey(field.id)) return false;
  final cell = cellOf(field, record);
  return cell is! UnreadableCell && foldCase(cell.text).contains(wanted);
}

List<String> _withStaying(CollectionData data, List<String> ids, Set<String> staying, List<String> previous) {
  final placed = {...ids};
  final followers = <String?, List<String>>{};
  final last = <String>[];
  String? before;
  for (final id in previous) {
    if (staying.contains(id) && data.placeOf(id) >= 0) {
      (followers[before] ??= []).add(id);
      placed.add(id);
    }
    if (placed.contains(id)) before = id;
  }
  final fresh = [
    for (final record in data.records)
      if (staying.contains(record.id) && !placed.contains(record.id)) record.id,
  ];
  for (final id in fresh) {
    final at = data.placeOf(id);
    final saved = at == 0 ? null : data.records[at - 1].id;
    if (at < data.records.length - 1 && saved != null && placed.contains(saved)) {
      (followers[saved] ??= []).insert(0, id);
    } else {
      last.add(id);
    }
    placed.add(id);
  }
  final out = <String>[];
  void follow(String? id) {
    final waiting = [...?followers[id]?.reversed];
    while (waiting.isNotEmpty) {
      final next = waiting.removeLast();
      out.add(next);
      waiting.addAll([...?followers[next]?.reversed]);
    }
  }

  follow(null);
  for (final id in ids) {
    out.add(id);
    follow(id);
  }
  return out..addAll(last);
}

/// The [records] under the choices of the field that groups [view], in the
/// field's order; a null choice, "No value", has the rest and comes last.
/// Groups without a record are left out. Null when the view has no group.
List<({CollectionChoice? choice, List<String> records})>? groupedRecords(
  CollectionData data,
  CollectionView view,
  List<String> records,
) {
  final field = view.group == null ? null : data.field(view.group!);
  if (field?.type != CollectionFieldType.choice) return null;
  final groups = <CollectionChoice?, List<String>>{};
  for (final id in records) {
    final record = data.record(id);
    if (record == null) continue;
    final cell = cellOf(field!, record);
    (groups[cell is ChoicesCell ? cell.choices.single : null] ??= []).add(id);
  }
  return [
    for (final choice in [...field!.choices, null])
      if (groups[choice] case final records?) (choice: choice, records: records),
  ];
}

/// What the box shows of [view]: its `records` in the order they show in, under
/// their `groups` when it has cards in groups. `ungrouped` is the order of the
/// sort alone, for the next [previous]; the rest is as for [shownRecords].
({List<String> records, List<({CollectionChoice? choice, List<String> records})>? groups, List<String> ungrouped})
recordsIn(
  CollectionData data,
  CollectionView view, {
  required DateTime today,
  String search = '',
  Set<String> staying = const {},
  List<String> previous = const [],
}) {
  final ungrouped = shownRecords(data, view, today: today, search: search, staying: staying, previous: previous);
  final groups = view.kind == CollectionViewKind.cards ? groupedRecords(data, view, ungrouped) : null;
  return (
    records: groups == null ? ungrouped : [for (final group in groups) ...group.records],
    groups: groups,
    ungrouped: ungrouped,
  );
}
