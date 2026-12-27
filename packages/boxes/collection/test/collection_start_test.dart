// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';
import 'package:noted_box_collection/src/model/collection_caps.dart' show firstCapOver;

import 'model_test_support.dart';

void main() {
  for (final start in CollectionStart.values) {
    group(start.label, () {
      final data = start.make();

      test('is read back as it is from saved data and from a file, whose names and caps are checked', () {
        final read = decodeCollectionFile(encodeCollectionFile(data));
        expect(read, isA<CollectionFileOk>(), reason: read is CollectionFileRefused ? read.reason : null);
        expect((read as CollectionFileOk).data, data);
        expect(codec.decode(codec.encode(data), codec.dataVersion), data);
        expect(firstCapOver(data, const CollectionLimits()), isNull);
      });

      test('has no records, a table first, and views whose rules, sorts and groups work', () {
        expect(data.records, isEmpty);
        expect(data.views.first.kind, CollectionViewKind.table);
        for (final view in data.views) {
          for (final rule in view.filter?.rules ?? const <CollectionRule>[]) {
            expect(ruleProblem(data, rule), isNull, reason: view.name);
          }
          for (final sort in view.sort) {
            expect(data.field(sort.field), isNotNull, reason: view.name);
          }
          if (view.group case final group?) {
            expect((view.kind, data.field(group)!.type), (CollectionViewKind.cards, CollectionFieldType.choice));
          }
          expect(data.fieldsIn(view), isNotEmpty);
        }
      });

      test('assumes no currency and no unit', () {
        expect(data.fields.map((field) => field.unit), everyElement(isNull));
        final words = [for (final field in data.fields) ...[field.name, ...field.choices.map((c) => c.name)]].join(' ');
        expect(words, isNot(matches(RegExp(r'[$€£¥]|USD|EUR|GBP'))));
      });

      test('has ids of its own each time', () {
        if (start == CollectionStart.empty) return;
        Set<String> ids(CollectionData of) => {
          for (final field in of.fields) ...[field.id, ...field.choices.map((c) => c.id)],
          ...of.views.map((view) => view.id),
        };
        expect(ids(data).intersection(ids(start.make())), isEmpty);
        expect(ids(data).length, data.views.length + data.fields.fold<int>(0, (n, f) => n + 1 + f.choices.length));
      });
    });
  }

  test('the maintenance log shows what is overdue before what is due, and leaves out what has no date', () {
    final start = CollectionStart.maintenance.make();
    final due = start.fields.firstWhere((field) => field.name == 'Next due').id;
    final data = decoded({
      ...jsonOf(start),
      'records': [
        for (final (id, date) in [
          ('later', '2028-01-01'),
          ('overdue', '2026-11-02'),
          ('soon', '2026-12-30'),
          ('none', null),
        ])
          {'id': id, 'made': '2026-12-01T00:00:00Z', 'values': {due: ?date}},
      ],
    });
    final view = data.views.firstWhere((view) => view.name == 'By due date');
    expect(shownRecords(data, view, today: DateTime(2026, 12, 24)), ['overdue', 'soon', 'later']);
  });

  test('what a quantity counts is a choice, metric and imperial alike', () {
    final units = CollectionStart.inventory.make().fields.firstWhere((field) => field.name == 'Counted in').choices;
    expect(units.map((choice) => choice.name), containsAll(['kg', 'lb', 'L', 'gal', 'm', 'ft']));
  });
}
