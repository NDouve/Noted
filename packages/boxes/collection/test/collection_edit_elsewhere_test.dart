// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_box_collection/src/model/collection_edit.dart';

import 'model_test_support.dart';

/// Every operation on [base], by name. They work on the records r1 and r2, on
/// the fields `text`, `choice` and `number`, and on the view v.
final Map<String, CollectionOutcome Function(CollectionCommands on)> operations = {
  'type': (on) => on.commitText('r1', 'text', 'new'),
  'pick': (on) => on.setCell('r1', 'checkbox', const CheckboxCell(false)),
  'clear': (on) => on.clear(['r1', 'r2'], ['text', 'choice']),
  'paste': (on) => on.paste(
    [
      ['a', '5'],
      ['b', 'x'],
      ['c', '6'],
    ],
    records: ['r1', 'r2'],
    fields: ['text', 'number'],
  ),
  'paste a new choice and field': (on) => on.paste(
    [
      ['Plane', 'more'],
    ],
    records: ['r1'],
    fields: ['choice'],
    more: PasteColumns.add,
  ),
  'add a record': (on) => on.addRecord(after: 'r1'),
  'duplicate': (on) => on.duplicateRecords({'r1', 'r2'}),
  'delete records': (on) => on.deleteRecords({'r1', 'r2'}),
  'move records': (on) => on.moveRecords({'r1', 'r2'}, after: 'r3'),
  'add a field': (on) => on.addField('New', CollectionFieldType.date, after: 'text', inView: 'v'),
  'rename a field': (on) => on.renameField('text', 'Renamed'),
  'set a unit': (on) => on.setUnit('number', 'kg'),
  'set a name and a unit': (on) => on.editField('number', name: 'Weight', unit: 'kg'),
  'move a field': (on) => on.moveField('text', after: 'number'),
  'delete a field': (on) => on.deleteField('choice'),
  'change a type': (on) => on.changeType(on.typeChange('text', CollectionFieldType.choice)!),
  'add a choice': (on) => on.addChoice('choice', 'New'),
  'rename a choice': (on) => on.renameChoice('choice', 'saw', 'Jigsaw'),
  'move a choice': (on) => on.moveChoice('choice', 'saw', after: 'lamp'),
  'delete a choice': (on) => on.deleteChoice('choice', 'saw'),
  'add a view': (on) => on.addView('New', CollectionViewKind.form, after: 'v'),
  'rename a view': (on) => on.renameView('v', 'Renamed'),
  'move a view': (on) => on.moveView('v', after: 'w'),
  'delete a view': (on) => on.deleteView('v'),
  'move a field in a view': (on) => on.moveFieldInView('v', 'choice'),
  'hide': (on) => on.setHidden('v', 'choice', hidden: true),
  'width': (on) => on.setWidth('v', 'text', 99),
  'sort': (on) => on.setSort('v', const [CollectionSort('number')]),
  'filter': (on) => on.setFilter('v', null),
  'group': (on) => on.setGroup('v', null),
};

CollectionData get base => decoded({
  'v': 1,
  'fields': fieldsJson,
  'records': [
    for (final (i, choice) in ['lamp', 'saw', 'saw', 'drill', 'lamp', 'saw'].indexed)
      {
        'id': 'r$i',
        'made': '2026-01-01T00:00:00Z',
        'changed': '2026-01-02T00:00:00Z',
        'values': {'text': 'text $i', 'number': i, 'choice': choice, 'longText': 'long $i'},
      },
  ],
  'views': [
    {
      'id': 'v',
      'name': 'Table',
      'kind': 'table',
      'fields': [
        {'id': 'text', 'width': 100},
        {'id': 'choice', 'width': 120},
      ],
      'sort': [
        {'field': 'choice'},
        {'field': 'longText', 'desc': true},
      ],
      'filter': {
        'match': 'all',
        'rules': [
          {
            'field': 'choice',
            'op': 'noneOf',
            'value': ['saw', 'drill'],
          },
          {'field': 'longText', 'op': 'notEmpty'},
        ],
      },
      'group': 'choice',
    },
    {'id': 'w', 'name': 'Cards', 'kind': 'cards', 'group': 'choice'},
  ],
});

/// Changes of other things, as another device or window makes them.
final CollectionEdit outside = CollectionEdit([
  const SetValues({
    'r3': RecordPatch({'longText': 'from outside'}),
    'r4': RecordPatch({'url': 'outside'}, changed: ('2026-12-30T00:00:00Z',)),
  }),
  PutItems(const RecordList(), [
    (item: CollectionRecord(id: 'out', made: stamp, values: const {'text': 'outside'}), after: 'r4', at: 5),
  ]),
  const TakeItems(RecordList(), {'r5'}),
  const SetField('longText', name: 'Outside'),
  const SetViewField('v', 'longText', width: (55,)),
  const SetView('w', name: 'Outside'),
  PutItems(const ViewList(), [
    (item: CollectionView.of(CollectionViewKind.form, id: 'x', name: 'Form'), after: 'w', at: 2),
  ]),
]);

void main() {
  operations.forEach((name, operate) {
    test('$name: undone and redone over outside changes it touches only its own things', () {
      final start = base;
      final done = changed(operate(on(start)));
      // The same outside changes with the operation and without it.
      final (both, _) = outside.applyTo(done.data);
      final (alone, _) = outside.applyTo(start);
      final (undone, redo) = done.undo.applyTo(both);
      expect(jsonOf(undone), jsonOf(alone));
      expect(jsonOf(redo.applyTo(undone).$1), jsonOf(both));
      // And what the outside changed is taken back over the operation.
      expect(jsonOf(outside.applyTo(done.data).$2.applyTo(both).$1), jsonOf(done.data));
    });

    test('$name: what it touched is gone, so it is passed over', () {
      final done = changed(operate(on(base)));
      final made = {
        for (final record in done.data.records)
          if (base.record(record.id) == null) record.id,
        for (final field in done.data.fields)
          if (base.field(field.id) == null) field.id,
        for (final view in done.data.views)
          if (base.view(view.id) == null) view.id,
      };
      final (gone, _) = CollectionEdit([
        TakeItems(const RecordList(), {'r1', 'r2', ...made}),
        TakeItems(const FieldList(), {'text', 'choice', 'number', 'checkbox', ...made}),
        TakeItems(const ViewList(), {'v', 'x', ...made}),
      ]).applyTo(done.data);
      final (undone, redo) = done.undo.applyTo(gone);
      for (final id in ['r0', 'r3', 'r4', 'r5']) {
        // Values whose field is gone aren't touched.
        if (name == 'delete a field') continue;
        expect(undone.record(id)!.values, gone.record(id)!.values);
      }
      // What it deleted itself comes back whole, and nothing else does.
      final back = switch (name) {
        'delete records' => {'r1', 'r2'},
        'delete a field' => {'choice'},
        'delete a view' => {'v'},
        _ => <String>{},
      };
      expect({
        ...idsOf(undone).toSet().difference(idsOf(gone).toSet()),
        for (final field in undone.fields)
          if (gone.field(field.id) == null) field.id,
        for (final view in undone.views)
          if (gone.view(view.id) == null) view.id,
      }, back);
      expect(jsonOf(redo.applyTo(undone).$1), jsonOf(gone));
    });
  });

  test('a record comes back beside its old neighbour, or near its old place', () {
    final done = changed(on(base).deleteRecords({'r2', 'r3'}));
    const move = CollectionEdit([
      MoveItems(RecordList(), [(item: 'r1', after: 'r5', at: 3)]),
    ]);
    expect(idsOf(done.undo.applyTo(move.applyTo(done.data).$1).$1), ['r0', 'r4', 'r5', 'r1', 'r2', 'r3']);
    final without = const CollectionEdit([
      TakeItems(RecordList(), {'r1'}),
    ]).applyTo(done.data).$1;
    expect(idsOf(done.undo.applyTo(without).$1), ['r0', 'r4', 'r2', 'r3', 'r5']);
  });

  test('a value changed elsewhere since stays, and so does its time', () {
    final done = changed(on(base).clear(['r1', 'r2'], ['text', 'number']));
    final other = const CollectionEdit([
      SetValues({
        'r1': RecordPatch({'text': 'newer'}, changed: ('2027-01-01T00:00:00Z',)),
      }),
    ]).applyTo(done.data).$1;
    final undone = done.undo.applyTo(other).$1;
    expect(undone.record('r1')!.values, containsPair('text', 'newer'));
    expect(undone.record('r1')!.values, containsPair('number', 1));
    expect(undone.record('r1')!.changed, '2027-01-01T00:00:00Z');
    expect(undone.record('r2'), base.record('r2'));
  });

  test('a rule that was changed elsewhere stays as it is when a choice comes back', () {
    final done = changed(on(base).deleteChoice('choice', 'saw'));
    const rule = CollectionRule('choice', 'anyOf', value: ['lamp']);
    final other = changed(on(done.data).setFilter('v', const CollectionFilter(rules: [rule]))).data;
    expect(done.undo.applyTo(other).$1.view('v')!.filter!.rules, [rule]);
  });

  test('a field that comes back leaves the group, the sort and the rules made since', () {
    final done = changed(on(base).deleteField('choice'));
    final other = CollectionEdit([
      const SetView('v', sort: [CollectionSort('number')], group: ('choices',)),
    ]).applyTo(done.data).$1;
    final view = done.undo.applyTo(other).$1.view('v')!;
    expect(view.group, 'choices');
    expect(view.sort, const [CollectionSort('choice'), CollectionSort('number')]);
    expect(view.filter!.rules.map((rule) => rule.field), ['choice', 'longText']);
  });
}
