// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'tracker_test_support.dart';

// What a tracker's filter and sort do to the commands: no action reaches an
// item the view hides, an added item is never lost to the filter, and a
// position is never saved from the rows shown.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));
  const features = FlowTrackerView(type: 'feature');

  group('a filter leaves hidden items selected', () {
    testWidgets('Roadmap: Delete, set status and Edit item act on nothing hidden', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'roadmap'));
      final rm = t.state<RoadmapViewState>(find.byType(RoadmapView));
      final r = t.renderObject<RenderBox>(key('flow-roadmap'));
      final row = rm.layout.byRow['w1']!.$2;
      await t.tapAt(r.localToGlobal(rm.contentToLocal(Offset(row.textLeft + 20, row.rect.center.dy))));
      await t.pump(const Duration(milliseconds: 400));
      expect(rm.selected, {'w1'});
      p.s.setTrackerView(features);
      await t.pump();
      expect(rm.layout.byRow.containsKey('w1'), isFalse, reason: 'the filter hides it');
      expect(rm.selected, isEmpty, reason: 'and it is no longer selected');
      expect(rm.hasSelection, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      rm.setStatusAt(1);
      p.s.editSelectedItem();
      await t.pumpAndSettle();
      expect(p.saved.itemsById.containsKey('w1'), isTrue);
      expect(p.saved.itemsById['w1']!.status, 'todo');
      expect(key('flow-item-dialog'), findsNothing);
      expect(p.c.canUndo, isFalse, reason: 'nothing was written');
      expect(p.c.page.node(p.boxId), isNotNull, reason: 'and the box stays');
    });

    testWidgets('Org chart: the same', (t) async {
      final p = await pumpTracker(t, trackerFlow(view: 'org'));
      final oc = t.state<OrgChartViewState>(find.byType(OrgChartView));
      final r = t.renderObject<RenderBox>(key('flow-org-chart'));
      await t.tapAt(r.localToGlobal(oc.contentToLocal(oc.layout.cards['w1']!.center)));
      await t.pump(const Duration(milliseconds: 400));
      expect(oc.selected, {'w1'});
      p.s.setTrackerView(features);
      await t.pump();
      expect(oc.layout.cards.containsKey('w1'), isFalse);
      expect(oc.selected, isEmpty);
      expect(oc.hasSelection, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      oc.setStatusAt(1);
      p.s.editSelectedItem();
      await t.pumpAndSettle();
      expect(p.saved.itemsById['w1']!.status, 'todo');
      expect(key('flow-item-dialog'), findsNothing);
      expect(p.c.canUndo, isFalse);
    });
  });
}
