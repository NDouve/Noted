// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_box_collection/src/model/collection_cell.dart' show cellReads;

import 'model_test_support.dart';

const int count = 10000;

int readsIn(void Function() work) {
  final before = cellReads;
  work();
  return cellReads - before;
}

int measuredIn(void Function() work) {
  final before = CollectionRecord.measured;
  work();
  return CollectionRecord.measured - before;
}

void main() {
  final data = box({
    for (var i = 0; i < count; i++)
      'r$i': {'text': 'Item ${(i * 7919) % count}', 'number': i % 10, 'choice': i.isEven ? 'saw' : 'lamp'},
  });
  final view = data.view('v')!;
  final today = DateTime(2026, 12, 24);

  test('a view reads only the values its rules and sorts ask for', () {
    expect(readsIn(() => expect(shownRecords(data, view, today: today), hasLength(count))), 0);
    final filtered = view.copyWith(
      filter: (const CollectionFilter(rules: [CollectionRule('number', 'eq', value: 3)]),),
      sort: const [CollectionSort('text')],
    );
    // One value for the rule of each record, one for the sort of each shown.
    expect(readsIn(() => expect(shownRecords(data, filtered, today: today), hasLength(1000))), count + 1000);
    final sorted = view.copyWith(sort: const [CollectionSort('text'), CollectionSort('number')]);
    expect(readsIn(() => shownRecords(data, sorted, today: today)), 2 * count);
    // Blanks aren't read, and a match ends the search in its record.
    expect(readsIn(() => shownRecords(data, view, today: today, search: 'item')), count);
    expect(readsIn(() => shownRecords(data, view, today: today, search: 'nothing')), 3 * count);
  });

  test('an edit measures only the records it changed', () {
    var next = data;
    // The first count of a box looks at every record, once.
    expect(measuredIn(() => next = changed(on(next).commitText('r5', 'text', 'x')).data), count);
    for (final (operate, records) in <(CollectionOutcome Function(CollectionCommands on), int)>[
      ((on) => on.commitText('r9999', 'text', 'y'), 1),
      ((on) => on.deleteRecords({'r3', 'r4'}), 0),
      ((on) => on.addRecord(after: 'r1'), 1),
      ((on) => on.moveRecords({'r6', 'r7'}), 0),
      ((on) => on.renameField('text', 'Other'), 0),
      ((on) => on.setWidth('v', 'text', 90), 0),
      ((on) => on.clear(['r7', 'r8'], ['text']), 2),
    ]) {
      late CollectionChanged done;
      expect(measuredIn(() => done = changed(operate(on(next)))), records);
      next = done.data;
      expect(next.bytes, decoded(jsonOf(next)).bytes);
    }
    expect(readsIn(() => on(next).commitText('r5', 'text', 'z')), lessThanOrEqualTo(2));
    expect(measuredIn(() => on(next).commitText('r5', 'text', 'z', forced: true)), 0);
  });

  test('the snapshot reads no further than it writes', () {
    late String text;
    final reads = readsIn(() => text = codec.snapshotText(data));
    final written = text.split('\n').length - 2;
    expect(written, lessThan(count));
    expect(reads, (written + 1) * data.fields.length);
  });

  test('a table reads a row when it is asked for', () {
    late CollectionTable table;
    expect(readsIn(() => table = readTable(data)!), 0);
    expect(readsIn(() => table.rowAt(5000)), data.fields.length);
  });

  test('a new version of the box finds its records in their places', () {
    final next = changed(on(data).commitText('r5', 'text', 'x')).data;
    expect(next.placeOf('r9999'), 9999);
    final less = changed(on(next).deleteRecords({'r0'})).data;
    expect(less.placeOf('r9999'), 9998);
    expect(less.placeOf('r0'), -1);
  });
}
