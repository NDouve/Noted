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

  // The chips for [room], as the list builds them (with the text style it
  // draws in), and the width they take once drawn.
  Future<(List<Widget>, double)> shown(WidgetTester t, double? room) async {
    late List<Widget> chips;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              chips = flowChipWidgets(
                data,
                item,
                palette,
                room: room,
                base: DefaultTextStyle.of(context).style,
              );
              return Align(
                alignment: Alignment.topLeft,
                child: Row(mainAxisSize: MainAxisSize.min, children: chips),
              );
            },
          ),
        ),
      ),
    );
    return (
      chips,
      chips.isEmpty ? 0.0 : t.getSize(find.byType(Row).last).width,
    );
  }

  testWidgets(
    'the title comes first: both chips only when it keeps 36 px, the Priority alone when it keeps 28, else none',
    (t) async {
      final (all, both) = await shown(t, null);
      expect(all, hasLength(2), reason: 'no limit: both');
      expect(
        (await shown(t, both + flowTitleRoomForType + 2)).$1,
        hasLength(2),
      );
      final (one, p) = await shown(t, both + flowTitleRoomForType - 2);
      expect(
        one,
        hasLength(1),
        reason: 'the title would keep under 36 px: the Priority alone',
      );
      expect(
        (await shown(t, p + flowTitleRoomForPriority + 2)).$1,
        hasLength(1),
      );
      expect(
        (await shown(t, p + flowTitleRoomForPriority - 2)).$1,
        isEmpty,
        reason: 'the title would keep under 28 px',
      );
    },
  );

  testWidgets(
    'in the list: at text scale 1 the Type and Priority chips both show in the 144 px title column; at scale 2 the Priority alone',
    (t) async {
      await pumpTracker(t, trackerFlow());
      expect(find.byKey(const ValueKey('flow-chip-w2-P0')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-chip-w2-Feature')), findsOneWidget, reason: 'the Type chip shows at the default column width');
      expect(find.byKey(const ValueKey('flow-chip-w1-Bug')), findsOneWidget);
      t.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpTracker(t, trackerFlow());
      expect(find.byKey(const ValueKey('flow-chip-w2-P0')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-chip-w2-Feature')), findsNothing, reason: 'the title would keep under 36 px, scaled with the text');
    },
  );

  testWidgets('the chips shown are never drawn smaller than their own size', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(children: flowChipWidgets(data, item, palette, room: 900)),
        ),
      ),
    );
    for (final text in t.widgetList<Text>(find.byType(Text))) {
      expect(text.style!.fontSize, flowListChipSize);
    }
  });
}
