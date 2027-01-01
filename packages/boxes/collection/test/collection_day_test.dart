// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A view with a filter about days follows the day.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/collection_model.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

/// `d24` to `d27`, each with that day of December; the view shows today's and
/// tomorrow's.
final CollectionData days = box(
  {
    for (var day = 24; day < 28; day++) 'd$day': {'text': 'Day $day', 'date': '2026-12-$day'},
  },
  view: {
    'filter': {
      'rules': [
        {'field': 'date', 'op': 'nextDays', 'value': 1},
      ],
    },
  },
);

final DateTime midnight = DateTime.utc(2026, 12, 25);
const Duration minute = Duration(minutes: 1);

void main() {
  late CollectionWorld w;

  Future<void> open(WidgetTester t, [CollectionData? data]) async {
    w = CollectionWorld(t, data ?? days)..time = midnight.subtract(minute);
    await w.pump();
  }

  /// The [by] after which the clock says [time].
  Future<void> wait(WidgetTester t, Duration by, DateTime time) async {
    w.time = time;
    await t.pump(by);
    await t.pump();
  }

  void resume(WidgetTester t) {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets('the shown records change at midnight, and at the next one', (t) async {
    await open(t);
    expect(w.editor.records, ['d24', 'd25']);
    await wait(t, minute, midnight);
    expect(w.editor.records, ['d25', 'd26']);
    await wait(t, const Duration(days: 1), midnight.add(const Duration(days: 1)));
    expect(w.editor.records, ['d26', 'd27']);
  });

  testWidgets('a clock that was set back is asked again at its own midnight', (t) async {
    await open(t);
    await wait(t, minute, midnight.subtract(minute));
    expect(w.editor.records, ['d24', 'd25']);
    await wait(t, minute, midnight);
    expect(w.editor.records, ['d25', 'd26']);
  });

  testWidgets('the shown records change when the app comes back on another day', (t) async {
    await open(t);
    final queries = CollectionEditor.queries;
    resume(t);
    await t.pump();
    expect(CollectionEditor.queries, queries, reason: 'it is the same day');
    w.time = midnight.add(const Duration(hours: 8));
    resume(t);
    await t.pump();
    expect(w.editor.records, ['d25', 'd26']);
    // The timer is for the midnight after this one.
    await wait(t, const Duration(hours: 16), midnight.add(const Duration(days: 1)));
    expect(w.editor.records, ['d26', 'd27']);
  });

  testWidgets('a clock that jumps to another day is seen within a minute', (t) async {
    await open(t);
    await wait(t, Duration.zero, midnight.subtract(const Duration(hours: 12)));
    resume(t);
    await wait(t, minute, midnight.add(const Duration(hours: 8)));
    expect(w.editor.records, ['d25', 'd26']);
  });

  testWidgets('a look at the clock on the same day queries nothing', (t) async {
    await open(t);
    w.time = midnight.subtract(const Duration(hours: 12));
    resume(t);
    final queries = CollectionEditor.queries, reads = w.clockReads;
    for (var i = 0; i < 10; i++) {
      await t.pump(minute);
    }
    expect(w.clockReads, greaterThan(reads), reason: 'it looked');
    expect(CollectionEditor.queries, queries);
  });

  testWidgets('the selected record stays selected', (t) async {
    await open(t);
    await w.click('d25', 'number');
    await wait(t, minute, midnight);
    expect((w.editor.records.first, w.active), ('d25', 'd25.number'));
  });

  testWidgets('an open draft stays, with its record, and is written there', (t) async {
    await open(t);
    await w.click('d24', 'text');
    await w.type('typed');
    await wait(t, minute, midnight);
    expect(w.editor.records, ['d24', 'd25', 'd26']);
    expect((w.draft?.record, w.active, w.draftText), ('d24', 'd24.text', 'typed'));
    await w.enter();
    expect((w.cell('d24', 'text'), w.order.length, w.notice), ('typed', 4, null));
  });

  testWidgets('the day is watched only while the shown view asks for it', (t) async {
    await open(t);
    Future<bool> watches() async {
      final reads = w.clockReads;
      await t.pump(const Duration(days: 2));
      return w.clockReads > reads;
    }

    expect(await watches(), isTrue);
    w.outsideEdit((c) => c.setFilter('v', const CollectionFilter(rules: [CollectionRule('date', 'nextDays')])));
    await w.settle();
    expect(await watches(), isFalse, reason: 'the rule has no value');
    w.outside(days);
    await w.settle();
    expect(await watches(), isTrue);
    await t.pumpWidget(const SizedBox());
    expect(await watches(), isFalse, reason: 'the box is gone');
  });
}
