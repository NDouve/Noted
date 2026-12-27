// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:noted_core/noted_core.dart';

import 'collection_cell.dart';
import 'collection_data.dart';
import 'json_value.dart';

/// A Collection box's undoable change: small steps applied in order. Each
/// names what it changes by id and passes over what is gone. Its inverse holds
/// only what the steps replaced.
final class CollectionEdit implements BoxEdit {
  const CollectionEdit(this.steps);

  final List<CollectionStep> steps;

  @override
  (Object?, BoxEdit) apply(Object? data) => applyTo(data! as CollectionData);

  (CollectionData, CollectionEdit) applyTo(CollectionData data) {
    var next = data;
    final undo = <CollectionStep>[];
    for (final step in steps) {
      final (after, back) = step.apply(next);
      next = after;
      if (back != null) undo.add(back);
    }
    return (next, CollectionEdit(List.unmodifiable(undo.reversed)));
  }
}

/// One step of a [CollectionEdit].
sealed class CollectionStep {
  const CollectionStep();

  /// The changed data and the step back; null when there was nothing to do.
  (CollectionData, CollectionStep?) apply(CollectionData data);
}

// Values

/// The change of one record.
final class RecordPatch {
  const RecordPatch(this.values, {this.changed, this.over});

  /// The new values by field id, [noValue] for none.
  final Map<String, Object?> values;

  /// The new time of change; null leaves it as it is.
  final (String?,)? changed;

  /// What an undo takes back. A value, or a time, that isn't this any more was
  /// changed elsewhere since, and stays.
  final RecordPatch? over;
}

/// Sets values, by record id. One whose field is gone is passed over.
final class SetValues extends CollectionStep {
  const SetValues(this.patches);

  final Map<String, RecordPatch> patches;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final fields = {for (final field in data.fields) field.id};
    final undo = <String, RecordPatch>{};
    final records = [...data.records];
    patches.forEach((id, patch) {
      final at = data.placeOf(id);
      if (at < 0) return;
      final old = records[at];
      final values = {...old.values}, before = <String, Object?>{}, after = <String, Object?>{};
      final over = patch.over;
      patch.values.forEach((field, value) {
        if (!fields.contains(field)) return;
        final now = values.containsKey(field) ? values[field] : noValue;
        if (over != null && !jsonEquals(now, over.values[field])) return;
        before[field] = now;
        after[field] = value;
        identical(value, noValue) ? values.remove(field) : values[field] = value;
      });
      if (before.isEmpty) return;
      final setsTime = patch.changed != null && (over?.changed == null || over!.changed!.$1 == old.changed);
      final next = old.withValues(Map.unmodifiable(values), setsTime ? patch.changed!.$1 : old.changed);
      records[at] = next;
      undo[id] = RecordPatch(
        before,
        changed: setsTime ? (old.changed,) : null,
        over: RecordPatch(after, changed: setsTime ? (next.changed,) : null),
      );
    });
    return undo.isEmpty ? (data, null) : (data.withChangedRecords(records), SetValues(undo));
  }
}

// Lists

/// One of the ordered lists of a box, its items known by id.
sealed class CollectionList<T> {
  const CollectionList();

  /// The items; null when what holds them is gone.
  List<T>? read(CollectionData data);
  CollectionData write(CollectionData data, List<T> items);
  String idOf(T item);
}

final class RecordList extends CollectionList<CollectionRecord> {
  const RecordList();

  @override
  List<CollectionRecord> read(CollectionData data) => data.records;

  @override
  CollectionData write(CollectionData data, List<CollectionRecord> items) => data.withRecords(items);

  @override
  String idOf(CollectionRecord item) => item.id;
}

final class FieldList extends CollectionList<CollectionField> {
  const FieldList();

  @override
  List<CollectionField> read(CollectionData data) => data.fields;

  @override
  CollectionData write(CollectionData data, List<CollectionField> items) => data.withFields(items);

  @override
  String idOf(CollectionField item) => item.id;
}

final class ViewList extends CollectionList<CollectionView> {
  const ViewList();

  @override
  List<CollectionView> read(CollectionData data) => data.views;

  @override
  CollectionData write(CollectionData data, List<CollectionView> items) => data.withViews(items);

  @override
  String idOf(CollectionView item) => item.id;
}

/// The choices of a field.
final class ChoiceList extends CollectionList<CollectionChoice> {
  const ChoiceList(this.field);

  final String field;

  @override
  List<CollectionChoice>? read(CollectionData data) => data.field(field)?.choices;

  @override
  CollectionData write(CollectionData data, List<CollectionChoice> items) =>
      _withField(data, field, (old) => old.copyWith(choices: List.unmodifiable(items)));

  @override
  String idOf(CollectionChoice item) => item.id;
}

/// The places of fields in a view.
final class ViewFieldList extends CollectionList<ViewField> {
  const ViewFieldList(this.view);

  final String view;

  @override
  List<ViewField>? read(CollectionData data) => _view(data, view)?.fields;

  @override
  CollectionData write(CollectionData data, List<ViewField> items) =>
      _withView(data, view, (old) => old.copyWith(fields: List.unmodifiable(items)));

  @override
  String idOf(ViewField item) => item.id;
}

CollectionView? _view(CollectionData data, String id) {
  for (final view in data.views) {
    if (view.id == id) return view;
  }
  return null;
}

CollectionData _withField(CollectionData data, String id, CollectionField Function(CollectionField old) change) =>
    data.withFields([for (final old in data.fields) old.id == id ? change(old) : old]);

CollectionData _withView(CollectionData data, String id, CollectionView Function(CollectionView old) change) =>
    data.withViews([for (final old in data.views) old.id == id ? change(old) : old]);

/// An item and its place: right after the one with the id [after], or first
/// when that is null. When that one is gone it goes to place [at].
typedef Placed<T> = ({T item, String? after, int at});

/// [items] with the [placed] ones in their places. Two for one place keep the
/// order they are given in.
List<T> _place<T>(List<T> items, List<Placed<T>> placed, String Function(T item) idOf) {
  final there = {for (final item in items) idOf(item)};
  final followers = <String?, List<T>>{};
  for (final (:item, :after, :at) in placed) {
    var before = after;
    if (before != null && !there.contains(before)) {
      final place = math.min(at, items.length);
      before = place == 0 ? null : idOf(items[place - 1]);
    }
    (followers[before] ??= []).add(item);
    // From here on, so that no two wait for each other.
    there.add(idOf(item));
  }
  final out = <T>[];
  void follow(String? id) {
    final waiting = [...?followers[id]?.reversed];
    while (waiting.isNotEmpty) {
      final item = waiting.removeLast();
      out.add(item);
      waiting.addAll([...?followers[idOf(item)]?.reversed]);
    }
  }

  follow(null);
  for (final item in items) {
    out.add(item);
    follow(idOf(item));
  }
  return out;
}

/// The items of [items] in [ids], each with its place.
List<Placed<T>> _placesOf<T>(List<T> items, Set<String> ids, String Function(T item) idOf) => [
  for (final (at, item) in items.indexed)
    if (ids.contains(idOf(item))) (item: item, after: at == 0 ? null : idOf(items[at - 1]), at: at),
];

/// Puts new items in a list; one whose id is there is passed over.
final class PutItems<T> extends CollectionStep {
  const PutItems(this.list, this.placed);

  final CollectionList<T> list;
  final List<Placed<T>> placed;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final items = list.read(data);
    if (items == null) return (data, null);
    final there = {for (final item in items) list.idOf(item)};
    final fresh = [
      for (final place in placed)
        if (there.add(list.idOf(place.item))) place,
    ];
    if (fresh.isEmpty) return (data, null);
    return (
      list.write(data, _place(items, fresh, list.idOf)),
      TakeItems(list, {for (final place in fresh) list.idOf(place.item)}),
    );
  }
}

/// Takes the items with [ids] out of a list.
final class TakeItems<T> extends CollectionStep {
  const TakeItems(this.list, this.ids);

  final CollectionList<T> list;
  final Set<String> ids;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final items = list.read(data);
    final taken = items == null ? <Placed<T>>[] : _placesOf(items, ids, list.idOf);
    if (taken.isEmpty) return (data, null);
    return (
      list.write(data, [
        for (final item in items!)
          if (!ids.contains(list.idOf(item))) item,
      ]),
      PutItems(list, taken),
    );
  }
}

/// Moves items of a list, by id.
final class MoveItems<T> extends CollectionStep {
  const MoveItems(this.list, this.moves);

  final CollectionList<T> list;
  final List<Placed<String>> moves;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final items = list.read(data);
    if (items == null) return (data, null);
    final old = {
      for (final place in _placesOf(items, {for (final move in moves) move.item}, list.idOf))
        list.idOf(place.item): place,
    };
    if (old.isEmpty) return (data, null);
    final moved = _place(
      [
        for (final item in items)
          if (!old.containsKey(list.idOf(item))) item,
      ],
      [
        for (final (:item, :after, :at) in moves)
          if (old[item] case final place?) (item: place.item, after: after, at: at),
      ],
      list.idOf,
    );
    return (
      list.write(data, moved),
      MoveItems(list, [
        for (final MapEntry(:key, :value) in old.entries) (item: key, after: value.after, at: value.at),
      ]),
    );
  }
}

// Parts of an item

/// Sets the parts of a field; a null leaves one as it is.
final class SetField extends CollectionStep {
  const SetField(this.id, {this.name, this.typeName, this.unit});

  final String id;
  final String? name;
  final String? typeName;
  final (String?,)? unit;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final old = data.field(id);
    if (old == null) return (data, null);
    return (
      _withField(data, id, (old) => old.copyWith(name: name, typeName: typeName, unit: unit)),
      SetField(
        id,
        name: name == null ? null : old.name,
        typeName: typeName == null ? null : old.typeName,
        unit: unit == null ? null : (old.unit,),
      ),
    );
  }
}

/// Names a choice.
final class SetChoiceName extends CollectionStep {
  const SetChoiceName(this.field, this.id, this.name);

  final String field;
  final String id;
  final String name;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final old = data.field(field)?.choice(id);
    if (old == null) return (data, null);
    return (
      _withField(
        data,
        field,
        (of) => of.copyWith(
          choices: List.unmodifiable([for (final choice in of.choices) choice.id == id ? old.renamed(name) : choice]),
        ),
      ),
      SetChoiceName(field, id, old.name),
    );
  }
}

/// Sets whole parts of a view; a null leaves one as it is.
final class SetView extends CollectionStep {
  const SetView(this.id, {this.name, this.sort, this.filter, this.group});

  final String id;
  final String? name;
  final List<CollectionSort>? sort;
  final (CollectionFilter?,)? filter;
  final (String?,)? group;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final old = _view(data, id);
    if (old == null) return (data, null);
    return (
      _withView(data, id, (old) => old.copyWith(name: name, sort: sort, filter: filter, group: group)),
      SetView(
        id,
        name: name == null ? null : old.name,
        sort: sort == null ? null : old.sort,
        filter: filter == null ? null : (old.filter,),
        group: group == null ? null : (old.group,),
      ),
    );
  }
}

/// Sets the width of a field in a view, or whether it is hidden; a null leaves
/// one as it is.
final class SetViewField extends CollectionStep {
  const SetViewField(this.view, this.field, {this.width, this.hidden});

  final String view;
  final String field;
  final (double?,)? width;
  final bool? hidden;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final old = _view(data, view)?.fieldOf(field);
    if (old == null) return (data, null);
    return (
      _withView(
        data,
        view,
        (of) => of.copyWith(
          fields: List.unmodifiable([
            for (final place in of.fields) place.id == field ? old.copyWith(width: width, hidden: hidden) : place,
          ]),
        ),
      ),
      SetViewField(view, field, width: width == null ? null : (old.width,), hidden: hidden == null ? null : old.hidden),
    );
  }
}

/// Takes a field out of a view's sort, filter and group.
final class TakeFieldUses extends CollectionStep {
  const TakeFieldUses(this.view, this.field);

  final String view;
  final String field;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final old = _view(data, view);
    if (old == null) return (data, null);
    final sorts = [
      for (final (at, sort) in old.sort.indexed)
        if (sort.field == field) (at, sort),
    ];
    final rules = [
      for (final (at, rule) in (old.filter?.rules ?? const <CollectionRule>[]).indexed)
        if (rule.field == field) (at, rule),
    ];
    final groups = old.group == field;
    if (sorts.isEmpty && rules.isEmpty && !groups) return (data, null);
    return (
      _withView(
        data,
        view,
        (old) => old.copyWith(
          sort: List.unmodifiable(old.sort.where((sort) => sort.field != field)),
          filter: rules.isEmpty
              ? null
              : (old.filter!.withRules([...old.filter!.rules.where((rule) => rule.field != field)]),),
          group: groups ? (null,) : null,
        ),
      ),
      PutFieldUses(view, field, sorts: sorts, rules: rules, groups: groups),
    );
  }
}

/// Puts a field back in a view's sort, filter and group.
final class PutFieldUses extends CollectionStep {
  const PutFieldUses(this.view, this.field, {this.sorts = const [], this.rules = const [], this.groups = false});

  final String view;
  final String field;
  final List<(int, CollectionSort)> sorts;
  final List<(int, CollectionRule)> rules;
  final bool groups;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    if (_view(data, view) == null) return (data, null);
    List<T> back<T>(List<T> items, List<(int, T)> put) {
      final all = [...items];
      for (final (at, item) in put) {
        all.insert(math.min(at, all.length), item);
      }
      return List.unmodifiable(all);
    }

    return (
      _withView(
        data,
        view,
        (old) => old.copyWith(
          sort: old.sort.any((sort) => sort.field == field) ? null : back(old.sort, sorts),
          filter: rules.isEmpty
              ? null
              : ((old.filter ?? const CollectionFilter()).withRules(back(old.filter?.rules ?? const [], rules)),),
          group: groups && old.group == null ? (field,) : null,
        ),
      ),
      TakeFieldUses(view, field),
    );
  }
}

/// Puts rules of a view's filter in the place of others. One that isn't there
/// any more is passed over.
final class SwapRules extends CollectionStep {
  const SwapRules(this.view, this.swaps);

  final String view;
  final List<({int at, CollectionRule from, CollectionRule to})> swaps;

  @override
  (CollectionData, CollectionStep?) apply(CollectionData data) {
    final filter = _view(data, view)?.filter;
    if (filter == null) return (data, null);
    final rules = [...filter.rules];
    final undo = <({int at, CollectionRule from, CollectionRule to})>[];
    for (final (:at, :from, :to) in swaps) {
      final place = at < rules.length && rules[at] == from ? at : rules.indexOf(from);
      if (place < 0) continue;
      rules[place] = to;
      undo.add((at: place, from: to, to: from));
    }
    if (undo.isEmpty) return (data, null);
    return (_withView(data, view, (old) => old.copyWith(filter: (filter.withRules(rules),))), SwapRules(view, undo));
  }
}
