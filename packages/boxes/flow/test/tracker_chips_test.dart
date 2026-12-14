// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Type and Priority chips of the Timeline's list keep their own size: when
// the column is too narrow the Priority is shown alone, then none.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_flow/src/tracker_chips.dart';

import 'tracker_test_support.dart';

void main() {
  const palette = FlowPalette(
    brightness: Brightness.light,
    background: Colors.white,
    axis: Colors.grey,
    grid: Colors.grey,
    weekend: Colors.grey,
    lane: Colors.grey,
    text: Colors.black,
    mutedText: Colors.grey,
    accent: Colors.blue,
    today: Colors.orange,
    warning: Colors.red,
    defaults: {},
  );

  final data = trackerFlow();
  final item = data.itemsById['w2']!; // Feature, P0

  test('room for both: both; too narrow for both: the Priority alone; too narrow for that: none', () {
    expect(flowChipWidgets(data, item, palette), hasLength(2), reason: 'no limit: both');
    expect(flowChipWidgets(data, item, palette, room: 400), hasLength(2));
    final one = flowChipWidgets(data, item, palette, room: 40);
    expect(one, hasLength(1));
    expect(flowChipWidgets(data, item, palette, room: 10), isEmpty);
  });

  testWidgets('the chips shown are never drawn smaller than their own size', (t) async {
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Row(children: flowChipWidgets(data, item, palette, room: 400)))));
    for (final text in t.widgetList<Text>(find.byType(Text))) {
      expect(text.style!.fontSize, flowListChipSize);
    }
  });
}
