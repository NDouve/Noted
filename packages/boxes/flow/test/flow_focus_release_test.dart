// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A flow box that goes away while it has the keyboard focus (a page change): the
// commands' toolbar outside it is told after the frame, not while the tree is
// locked.

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';

import 'flow_test_support.dart';

void main() {
  final views = <String, Widget Function(FlowModule, FakeFlowBox)>{
    'Timeline': (m, b) => FlowBoxView(module: m, box: b, editable: true),
    'Org chart': (m, b) => OrgChartView(module: m, box: b, editable: true),
    'Roadmap': (m, b) => RoadmapView(module: m, box: b, editable: true),
  };

  for (final MapEntry(key: name, value: view) in views.entries) {
    testWidgets('$name: the toolbar lets go of a box that went away', (t) async {
      final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      final box = FakeFlowBox(sampleFlow());
      Widget page({required bool withBox}) => MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              ValueListenableBuilder(
                valueListenable: module.focused,
                builder: (_, target, _) => Text(target == null ? 'off' : 'on', key: const ValueKey('toolbar')),
              ),
              if (withBox) SizedBox(width: 900, height: 400, child: view(module, box)),
            ],
          ),
        ),
      );
      String toolbar() => t.widget<Text>(find.byKey(const ValueKey('toolbar'))).data!;

      await t.pumpWidget(page(withBox: true));
      await t.tap(switch (name) {
        'Org chart' => find.byType(OrgChartView),
        'Roadmap' => find.byType(RoadmapView),
        _ => find.byKey(const ValueKey('flow-cell-a-title')),
      });
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      expect(toolbar(), 'on');

      await t.pumpWidget(page(withBox: false));
      expect(t.takeException(), isNull);
      expect(t.binding.hasScheduledFrame, isTrue, reason: 'nothing else asks for the frame that shows it');
      await t.pump();
      expect((toolbar(), module.focused.value), ('off', null));
    });
  }
}
