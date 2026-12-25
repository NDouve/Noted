// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'model_test_support.dart';

typedef Json = Map<String, Object?>;

/// A stored box as plain JSON, and every command done the simple way.
final class Naive {
  Naive(this.json);

  final Json json;

  List<Json> _list(Json of, String name) => ((of[name] ??= <Object?>[]) as List).cast<Json>();

  List<Json> get records => _list(json, 'records');
  List<Json> get fields => _list(json, 'fields');
  List<Json> get views => _list(json, 'views');

  Json record(String id) => records.firstWhere((record) => record['id'] == id);
  Json field(String id) => fields.firstWhere((field) => field['id'] == id);
  Json view(String id) => views.firstWhere((view) => view['id'] == id);
  Json valuesOf(Json record) => (record['values'] ??= <String, Object?>{}) as Json;

  /// Sets a value, null for none, and the time of change.
  void put(String id, String field, Object? value) {
    final at = record(id);
    value == null ? valuesOf(at).remove(field) : valuesOf(at)[field] = value;
    at['changed'] = stamp;
  }

  /// A list in a new order: those [move] picks, together after [after].
  static void reorder(List<Object?> list, bool Function(Json item) move, String? after) {
    final items = [...list.cast<Json>()];
    final moving = items.where(move).toList();
    final rest = items.where((item) => !move(item)).toList();
    rest.insertAll(after == null ? 0 : rest.indexWhere((item) => item['id'] == after) + 1, moving);
    list
      ..clear()
      ..addAll(rest);
  }

  /// The places of the fields in a view, the ones it doesn't list after them.
  List<Json> listed(Json view, [String? upTo]) {
    final list = _list(view, 'fields');
    if (upTo != null && list.any((place) => place['id'] == upTo)) return list;
    for (final field in fields) {
      if (!list.any((place) => place['id'] == field['id'])) {
        (view['fields']! as List).add(<String, Object?>{'id': field['id']});
      }
      if (field['id'] == upTo) break;
    }
    return _list(view, 'fields');
  }

  /// Without the empty lists and maps that the box doesn't store.
  Json get stored {
    for (final record in records) {
      if ((record['values'] as Map?)?.isEmpty ?? false) record.remove('values');
      if (record['changed'] == record['made']) record.remove('changed');
    }
    for (final field in fields) {
      if ((field['options'] as List?)?.isEmpty ?? false) field.remove('options');
    }
    for (final view in views) {
      for (final part in ['fields', 'sort']) {
        if ((view[part] as List?)?.isEmpty ?? false) view.remove(part);
      }
    }
    return json;
  }
}

/// A random command: its name, what it came to, and [naive] with the same done
/// to it. Null when there is nothing for it to do.
(String, CollectionOutcome)? step(RandomCollections random, CollectionData data, Naive naive) {
  final commands = on(data);
  String record() => random.pick(data.records).id;
  String field() => random.pick(data.fields).id;
  String view() => random.pick(data.views).id;
  Set<String> some() => {record(), record(), record()};
  String? otherThan(Iterable<String> ids, Set<String> not) =>
      random.rarely ? null : ids.where((id) => !not.contains(id)).elementAtOrNull(random.random.nextInt(8));
  final fresh = 'New ${random.random.nextInt(1 << 30)}';

  switch (random.random.nextInt(24)) {
    case 0 || 1 || 2:
      final r = record();
      final (f, text, value) = random.pick<(String, String, Object?)>(const [
        ('text', 'typed', 'typed'),
        ('longText', 'a\nb', 'a\nb'),
        ('number', '007', 7),
        ('date', '24 Dec 2026', '2026-12-24'),
        ('checkbox', 'no', false),
        ('choice', 'drill', 'drill'),
        ('choices', 'Lamp; saw', ['lamp', 'saw']),
        ('url', 'a.example', 'a.example'),
        ('page', 'noted:page/00000000000000cc', {'page': '00000000000000cc', 'title': ''}),
      ]);
      if (data.field(f) == null || !cellAt(data, r, f).isEditable || data.field(f)!.typeName != f) return null;
      if (f.startsWith('choice') && ['saw', 'drill', 'lamp'].any((id) => data.field(f)!.choiceNamed(id)?.id != id)) {
        return null;
      }
      final outcome = commands.commitText(r, f, text);
      if (outcome is CollectionChanged) naive.put(r, f, value);
      return ('type $text in $f', outcome);
    case 3:
      final rows = some(), columns = {field(), field()};
      for (final r in rows) {
        for (final f in columns) {
          if (naive.valuesOf(naive.record(r)).containsKey(f)) naive.put(r, f, null);
        }
      }
      return ('clear', commands.clear([...rows], [...columns]));
    case 4:
      final after = random.rarely ? null : record();
      final outcome = commands.addRecord(after: after);
      final made = <String, Object?>{'id': changed(outcome).records.single, 'made': stamp};
      naive.records.insert(after == null ? naive.records.length : naive.records.indexOf(naive.record(after)) + 1, made);
      return ('add record', outcome);
    case 5:
      final ids = some();
      final outcome = commands.duplicateRecords(ids);
      final copies = [
        for (final source in naive.records)
          if (ids.contains(source['id']))
            <String, Object?>{...jsonOf(CollectionData()), ...source, 'made': stamp}
              ..remove('changed')
              ..remove('v')
              ..remove('fields')
              ..remove('views')
              ..remove('records'),
      ];
      for (final (i, id) in changed(outcome).records.indexed) {
        copies[i]['id'] = id;
        if (copies[i]['values'] case final Json values) copies[i]['values'] = <String, Object?>{...values};
      }
      final last = naive.records.lastIndexWhere((record) => ids.contains(record['id']));
      naive.records.insertAll(last + 1, copies);
      return ('duplicate', outcome);
    case 6:
      if (data.records.length < 6) return null;
      final ids = some();
      naive.records.removeWhere((record) => ids.contains(record['id']));
      return ('delete records', commands.deleteRecords(ids));
    case 7:
      final ids = some(), after = otherThan(idsOf(data), ids);
      Naive.reorder(naive.json['records']! as List, (item) => ids.contains(item['id']), after);
      return ('move records', commands.moveRecords(ids, after: after));
    case 8:
      final r = record();
      // Before the first of the others is at the start.
      final first = idsOf(data).firstWhere((id) => id != r);
      Naive.reorder(naive.json['records']! as List, (item) => item['id'] == r, null);
      return ('move record before', commands.moveRecords({r}, before: first));
    case 9:
      final f = field();
      final outcome = commands.addField(fresh, CollectionFieldType.number, unit: ' kg ', after: f);
      naive.fields.insert(naive.fields.indexOf(naive.field(f)) + 1, {
        'id': changed(outcome).item,
        'name': fresh,
        'type': 'number',
        'unit': 'kg',
      });
      return ('add field', outcome);
    case 10:
      final f = field();
      naive.field(f)['name'] = fresh;
      return ('rename field', commands.renameField(f, fresh));
    case 11:
      final f = field(), unit = random.pick([null, 'W', 'mm']);
      unit == null ? naive.field(f).remove('unit') : naive.field(f)['unit'] = unit;
      return ('unit', commands.setUnit(f, unit));
    case 12:
      final f = field(), after = otherThan(data.fields.map((field) => field.id), {f});
      Naive.reorder(naive.json['fields']! as List, (item) => item['id'] == f, after);
      return ('move field', commands.moveField(f, after: after));
    case 13:
      if (data.fields.length < 5) return null;
      final f = field();
      naive.fields.removeWhere((field) => field['id'] == f);
      for (final record in naive.records) {
        naive.valuesOf(record).remove(f);
      }
      for (final view in naive.views) {
        for (final (part, key) in [('fields', 'id'), ('sort', 'field')]) {
          (view[part] as List?)?.removeWhere((item) => (item as Json)[key] == f);
        }
        ((view['filter'] as Json?)?['rules'] as List?)?.removeWhere((rule) => (rule as Json)['field'] == f);
        if (view['group'] == f) view.remove('group');
      }
      return ('delete field $f', commands.deleteField(f));
    case 14:
      final f = random.pick(['choice', 'choices']);
      if (data.field(f) == null) return null;
      final choices = data.field(f)!.choices;
      if (choices.isEmpty) return null;
      final id = random.pick(choices).id;
      ((naive.field(f)['options']! as List).cast<Json>().firstWhere((choice) => choice['id'] == id))['name'] = fresh;
      return ('rename choice', commands.renameChoice(f, id, fresh));
    case 15:
      final f = random.pick(['choice', 'choices']);
      if (data.field(f) == null) return null;
      final outcome = commands.addChoice(f, fresh);
      ((naive.field(f)['options'] ??= <Object?>[]) as List).add(<String, Object?>{
        'id': changed(outcome).item,
        'name': fresh,
      });
      return ('add choice', outcome);
    case 16:
      final f = random.pick(['choice', 'choices']);
      final id = data.field(f)?.choices.lastOrNull?.id;
      if (id == null) return null;
      Naive.reorder(naive.field(f)['options']! as List, (item) => item['id'] == id, null);
      return ('move choice', commands.moveChoice(f, id));
    case 17:
      final f = random.pick(['choice', 'choices']);
      final id = data.field(f)?.choices.firstOrNull?.id;
      if (id == null) return null;
      (naive.field(f)['options']! as List).removeWhere((choice) => (choice as Json)['id'] == id);
      for (final record in naive.records) {
        final value = naive.valuesOf(record)[f];
        if (value == id) naive.put(record['id']! as String, f, null);
        if (value is List && value.contains(id)) {
          final left = [...value]..remove(id);
          naive.put(record['id']! as String, f, left.isEmpty ? null : left);
        }
      }
      for (final view in naive.views) {
        for (final rule in ((view['filter'] as Json?)?['rules'] as List?) ?? const []) {
          if ((rule as Json)['field'] == f && rule['value'] is List) {
            rule['value'] = [...rule['value']! as List]..remove(id);
          }
        }
      }
      return ('delete choice $id of $f', commands.deleteChoice(f, id));
    case 18:
      final v = view();
      final outcome = commands.addView(fresh, CollectionViewKind.cards, after: v);
      naive.views.insert(naive.views.indexOf(naive.view(v)) + 1, {
        'id': changed(outcome).item,
        'name': fresh,
        'kind': 'cards',
      });
      return ('add view', outcome);
    case 19:
      final v = view();
      if (random.random.nextBool() && data.views.length > 1) {
        naive.views.removeWhere((view) => view['id'] == v);
        return ('delete view', commands.deleteView(v));
      }
      naive.view(v)['name'] = fresh;
      return ('rename view', commands.renameView(v, fresh));
    case 20:
      final v = view(), f = field(), after = otherThan(data.fields.map((field) => field.id), {f});
      final before = [...naive.listed(naive.view(v)).map((place) => place['id'])];
      Naive.reorder(naive.view(v)['fields']! as List, (item) => item['id'] == f, after);
      if ('$before' == '${naive.listed(naive.view(v)).map((place) => place['id']).toList()}') return null;
      return ('move field in view', commands.moveFieldInView(v, f, after: after));
    case 21:
      final v = view(), f = field(), hide = random.random.nextBool();
      final place = data.view(v)!.fieldOf(f);
      if ((place?.hidden ?? false) == hide) return null;
      final to = naive.listed(naive.view(v), f).firstWhere((place) => place['id'] == f);
      hide ? to['hidden'] = true : to.remove('hidden');
      return ('hide $hide', commands.setHidden(v, f, hidden: hide));
    case 22:
      final v = view(), f = field();
      naive.listed(naive.view(v), f).firstWhere((place) => place['id'] == f)['width'] = 222;
      return ('width', commands.setWidth(v, f, 222));
    default:
      final v = view();
      switch (random.random.nextInt(4)) {
        case 0:
          naive.view(v)['sort'] = [
            {'field': 'date', 'desc': true},
          ];
          return ('sort', commands.setSort(v, const [CollectionSort('date', descending: true)]));
        case 1:
          naive.view(v)['filter'] = {
            'match': 'any',
            'rules': [
              {'field': 'text', 'op': 'contains', 'value': fresh},
            ],
          };
          return (
            'filter',
            commands.setFilter(
              v,
              CollectionFilter(
                match: 'any',
                rules: [CollectionRule('text', 'contains', value: fresh)],
              ),
            ),
          );
        case 2:
          naive.view(v).remove('filter');
          return ('no filter', commands.setFilter(v, null));
        default:
          final group = data.field('choice') == null || random.random.nextBool() ? null : 'choice';
          group == null ? naive.view(v).remove('group') : naive.view(v)['group'] = group;
          return ('group', commands.setGroup(v, group));
      }
  }
}

void runSeeds(int first, int last, Set<String> met) {
  for (var seed = first; seed < last; seed++) {
    final random = RandomCollections(Random(seed));
    var data = random.data();
    var json = jsonOf(data);
    final states = [data];
    final undos = <CollectionEdit>[];
    final log = <String>[];
    for (var i = 0; i < 15; i++) {
      final naive = Naive(jsonOf(data));
      final done = step(random, data, naive);
      if (done == null) continue;
      final (name, outcome) = done;
      log.add(name);
      met.add(name.split(' ').first);
      final reason = 'seed $seed: ${log.join(', ')}';
      if (outcome is CollectionChanged) {
        // The command and its edit do the same.
        data = outcome.data;
        states.add(data);
        undos.add(outcome.undo);
      } else {
        expect(outcome, isA<CollectionUnchanged>(), reason: reason);
      }
      json = jsonOf(data);
      expect(json, naive.stored, reason: reason);
      expect(data.bytes, decoded(json).bytes, reason: reason);
      expect(
        [for (final id in idsOf(data)) data.placeOf(id)],
        [for (var i = 0; i < data.records.length; i++) i],
        reason: reason,
      );
    }
    // All the way back and forth again, twice.
    final reason = 'seed $seed: ${log.join(', ')}';
    var steps = undos;
    var expected = states;
    for (var pass = 0; pass < 4; pass++) {
      final inverses = <CollectionEdit>[];
      for (var i = steps.length - 1; i >= 0; i--) {
        final (back, inverse) = steps[i].apply(data);
        data = back! as CollectionData;
        expect(data, expected[i], reason: 'pass $pass, step $i of $reason');
        inverses.add(inverse as CollectionEdit);
      }
      steps = inverses;
      expected = expected.reversed.toList();
    }
    expect(data, states.last);
  }
}

void main() {
  for (var part = 0; part < 4; part++) {
    test('random commands match plain JSON, undone and redone (part ${part + 1})', () {
      final met = <String>{};
      runSeeds(part * 150, part * 150 + 150, met);
      expect(
        met,
        containsAll([
          'type',
          'clear',
          'add',
          'duplicate',
          'delete',
          'move',
          'rename',
          'unit',
          'hide',
          'width',
          'sort',
          'filter',
          'group',
        ]),
      );
    });
  }
}
