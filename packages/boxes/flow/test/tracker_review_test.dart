// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// When the Review panel calls an item stalled (0312): in progress with a start
// more than 14 days before today, work items only.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/src/tracker_support.dart';
import 'package:noted_core/noted_core.dart';

final int _today = parseFlowDate('2026-12-20')!;

/// An item in progress that started [age] days before today.
FlowItem _item(String id, {int? age = 30, Map<String, Object?> more = const {}}) => FlowItem({
  'id': id,
  'title': id,
  'status': 'doing',
  'order': id,
  'start': ?(age == null ? null : formatFlowDate(_today - age)),
  ...more,
});

List<String> _stalled(List<FlowItem> items, {List<FlowStatus>? statuses}) => [
  for (final i in trackerReviewOf(
    FlowData(
      top: const {
        'view': 'timeline',
        'tracker': {'v': 1},
      },
      statuses: statuses ?? flowTrackerStatuses(),
      groups: const [],
      items: items,
      links: const [],
    ),
    _today,
  ).stalled)
    i.id,
];

void main() {
  test('a start 14 days ago is not stalled, 15 is', () {
    expect(_stalled([_item('a', age: 14), _item('b', age: 15)]), ['b']);
  });

  test('a done status is never in progress, whatever its id or label', () {
    final statuses = [
      FlowStatus(const {'id': 'doing', 'label': 'Shipped', 'done': true, 'order': 'a'}),
      FlowStatus(const {'id': 'x', 'label': 'In progress', 'done': true, 'order': 'b'}),
      FlowStatus(const {'id': 'y', 'label': 'IN PROGRESS', 'order': 'c'}),
    ];
    expect(
      _stalled([
        _item('a'),
        _item('b', more: {'status': 'x'}),
        _item('c', more: {'status': 'y'}),
      ], statuses: statuses),
      ['c'],
    );
  });

  test('an item without a start date is never stalled', () {
    expect(_stalled([_item('a', age: null), _item('b')]), ['b']);
  });

  for (final (name, fields) in <(String, Map<String, Object?>)>[
    ('the Inbox', {'kind': FlowItemKind.inbox}),
    ('the Triage', {'kind': FlowItemKind.triage}),
    ('a phase', {'kind': FlowItemKind.phase, 'state': FlowPhaseStateValue.active}),
    ('a brief', {
      'brief': {'goal': 'g'},
    }),
  ]) {
    test('$name is left out', () {
      expect(_stalled([_item('a', more: fields), _item('b')]), ['b']);
    });
  }

  // An item keeps no edit time: what an edit today leaves is today's values.
  test('an old item edited today is still stalled', () {
    final edited = _item('a').withFields({
      'title': 'renamed',
      'progress': 90,
      'end': formatFlowDate(_today),
    });
    expect(_stalled([edited as FlowItem]), ['a']);
  });
}
