// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

FlowItem _item(String id, {Map<String, Object?> more = const {}}) =>
    FlowItem({'id': id, 'title': 'Item $id', 'status': 'todo', 'order': 'm', ...more});

FlowLink _link(String id, String from, String to, {String kind = 'leads'}) =>
    FlowLink({'id': id, 'from': from, 'to': to, 'kind': kind});

FlowData _flow(List<FlowItem> items, List<FlowLink> links) =>
    FlowData(top: const {'view': 'flow'}, statuses: FlowData.defaultStatuses(), items: items, links: links);

void main() {
  group('layout', () {
    test('a cycle is broken at the back-edge a DFS in id order finds; layers go down', () {
      final d = _flow(
        [_item('c'), _item('a'), _item('b')],
        [_link('z1', 'a', 'b'), _link('y2', 'b', 'c', kind: 'depends'), _link('x3', 'c', 'a')],
      );
      final l = layoutFlowchart(d);
      expect(l.backEdges, {'x3'});
      expect(l.nodes['a']!.top, lessThan(l.nodes['b']!.top));
      expect(l.nodes['b']!.top, lessThan(l.nodes['c']!.top));
      expect(l.edges, hasLength(3), reason: 'a back-edge is still drawn');
      final again = layoutFlowchart(d);
      for (final id in ['a', 'b', 'c']) {
        expect(again.nodes[id], l.nodes[id], reason: 'the same data gives the same layout');
      }
    });

    test('an item with pos is drawn there; reports and label links are drawn but not laid out', () {
      final d = _flow(
        [_item('a'), _item('b', more: {'pos': [400, -120]}), _item('c')],
        [_link('l1', 'a', 'c', kind: 'reports'), _link('l2', 'a', 'b', kind: 'label')],
      );
      final l = layoutFlowchart(d);
      expect(l.nodes['b']!.topLeft, const Offset(400, -120));
      expect(l.nodes['a']!.top, l.nodes['c']!.top, reason: 'a reports link sets no layer');
      expect(l.edges.map((e) => e.link.id), ['l1', 'l2']);
      expect(l.bounds.contains(const Offset(400, -120)), isTrue);
      expect(l.itemAt(l.nodes['b']!.center), 'b');
    });

    test('a connector is orthogonal and ends on the target', () {
      const a = Rect.fromLTWH(0, 0, 160, 56), b = Rect.fromLTWH(300, 200, 160, 56);
      final pts = flowConnector(a, b);
      expect(pts.first, a.bottomCenter);
      expect(pts.last, b.topCenter);
      for (var i = 0; i + 1 < pts.length; i++) {
        expect(pts[i].dx == pts[i + 1].dx || pts[i].dy == pts[i + 1].dy, isTrue);
      }
    });

    test('the decision shape is a diamond', () {
      const r = Rect.fromLTWH(0, 0, 160, 56);
      final diamond = FlowchartPainter.shapePath(_item('d', more: {'shape': 'decision'}), r);
      expect(diamond.contains(r.center), isTrue);
      expect(diamond.contains(const Offset(4, 4)), isFalse);
      expect(FlowchartPainter.shapePath(_item('e'), r).contains(const Offset(4, 4)), isTrue);
    });
  });

  group('view', () {
    late FakeFlowBox box;

    Future<void> pump(WidgetTester t, FlowData data, {bool editable = true}) async {
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      box = FakeFlowBox(data, readOnly: !editable);
      final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: 900, height: 400, child: FlowBoxView(module: module, box: box, editable: editable)),
            ),
          ),
        ),
      );
    }

    FlowBoxViewState state(WidgetTester t) => t.state<FlowBoxViewState>(find.byType(FlowBoxView));

    Offset onChart(WidgetTester t, Offset world) {
      final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-flowchart')));
      return r.localToGlobal(world - state(t).flowchartScroll);
    }

    Future<void> drag(WidgetTester t, Offset from, Offset by, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
      final g = await t.startGesture(from, kind: kind);
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(from + by * (i / 10));
        await t.pump();
      }
      await g.up();
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    }

    Future<void> tap(WidgetTester t, Offset at) async {
      await t.tapAt(at);
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    }

    FlowData chart() => sampleFlow().withTop({'view': 'flow'});

    testWidgets('the view switch shows the flowchart, saved without changing items, links, statuses or groups', (t) async {
      await pump(t, sampleFlow());
      expect(find.byKey(const ValueKey('flow-timeline')), findsOneWidget);
      final before = box.data;
      await t.tap(find.byKey(const ValueKey('flow-view-flow')));
      await t.pump();
      expect(box.data.view, FlowView.flowchart);
      expect(box.commits, hasLength(1));
      for (final k in FlowKind.values) {
        expect(box.data.records(k), before.records(k));
      }
      expect(find.byKey(const ValueKey('flow-flowchart')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-zoom-day')), findsNothing, reason: 'zoom is the timeline\'s');
      await t.tap(find.byKey(const ValueKey('flow-view-org')));
      await t.pump();
      expect(box.data.view, FlowView.orgChart);
      expect(find.byKey(const ValueKey('flow-org-chart')), findsOneWidget);
      expect(find.byType(OrgChartView), findsOneWidget);
      expect(find.byType(FlowHeader), findsOneWidget, reason: 'the box view draws the one header');
      expect(find.byKey(const ValueKey('flow-zoom-day')), findsNothing, reason: 'zoom is the timeline\'s');
      expect(find.byKey(const ValueKey('flow-org-fit')), findsOneWidget);
    });

    testWidgets('dragging an item moves it, in one commit, unknown keys kept', (t) async {
      await pump(t, chart());
      final r = state(t).flowchart.nodes['a']!;
      await drag(t, onChart(t, r.center), const Offset(120, 60));
      expect(box.commits, hasLength(1));
      final a = box.data.itemsById['a']!;
      expect(a.pos, (r.left.round() + 120, r.top.round() + 60));
      expect(a.fields['x-keep'], [1, 2]);
      expect(state(t).flowchart.nodes['a']!.topLeft, Offset(r.left + 120, r.top + 60));
    });

    testWidgets('a drag from an edge handle to another item adds a leads link', (t) async {
      await pump(t, chart());
      final s = state(t);
      await tap(t, onChart(t, s.flowchart.nodes['a']!.center));
      expect(s.selected, {'a'});
      final handle = s.flowchart.handlesOf('a')[1];
      final target = s.flowchart.nodes['c']!.center;
      await drag(t, onChart(t, handle), target - handle);
      expect(box.data.links.where((l) => l.from == 'a' && l.to == 'c' && l.linkKind == 'leads'), hasLength(1));
      expect(box.data.itemsById['a']!.pos, isNull, reason: 'a link drag moves nothing');
    });

    testWidgets('a double-click on empty space adds an item there and edits its title', (t) async {
      await pump(t, chart());
      final s = state(t);
      final empty = s.flowchart.nodes['b']!.bottomRight + const Offset(200, 20);
      final at = onChart(t, empty);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump();
      expect(box.data.items, hasLength(4));
      expect(find.byKey(const ValueKey('flow-node-editor')), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('flow-node-editor')), 'Ship');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      final added = box.data.items.firstWhere((i) => i.title == 'Ship');
      expect(added.pos, isNotNull);
      expect(state(t).flowchart.nodes[added.id]!.contains(empty), isTrue);
      // The double-tap recognizer's countdown (kDoubleTapMinTime) runs out.
      await t.pump(const Duration(milliseconds: 500));
    });

    for (final how in ['Tab', 'focus going elsewhere']) {
      testWidgets('$how saves the title being edited and closes its editor', (t) async {
        await pump(t, chart());
        final at = onChart(t, state(t).flowchart.nodes['b']!.center);
        await t.tapAt(at);
        await t.pump(const Duration(milliseconds: 50));
        await t.tapAt(at);
        await t.pump();
        await t.enterText(find.byKey(const ValueKey('flow-node-editor')), 'Renamed');
        if (how == 'Tab') {
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
        } else {
          FocusManager.instance.primaryFocus!.unfocus();
        }
        await t.pump();
        await t.pump();
        expect(find.byKey(const ValueKey('flow-node-editor')), findsNothing);
        expect(box.data.itemsById['b']!.title, 'Renamed');
        await t.pump(const Duration(milliseconds: 500));
      });
    }

    testWidgets('a double click on another shape while a title is edited saves it and edits the other', (t) async {
      await pump(t, chart());
      Future<void> dbl(String id) async {
        final at = onChart(t, state(t).flowchart.nodes[id]!.center);
        await t.tapAt(at);
        await t.pump(const Duration(milliseconds: 50));
        await t.tapAt(at);
        await t.pump(const Duration(milliseconds: 500));
      }

      await dbl('b');
      await t.enterText(find.byKey(const ValueKey('flow-node-editor')), 'Renamed');
      await dbl('c');
      expect(box.data.itemsById['b']!.title, 'Renamed');
      expect(t.widget<TextField>(find.byKey(const ValueKey('flow-node-editor'))).controller!.text, box.data.itemsById['c']!.title);
    });

    testWidgets('quick status from the badge, and Delete removes the selection', (t) async {
      await pump(t, chart());
      final s = state(t);
      await t.tapAt(onChart(t, s.flowchart.badgeOf('b')!.center));
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('flow-status-item-done')).last);
      await t.pumpAndSettle();
      expect(box.data.itemsById['b']!.status, 'done');

      await tap(t, onChart(t, state(t).flowchart.nodes['c']!.center));
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      expect(box.data.itemsById.containsKey('c'), isFalse);
    });

    testWidgets('touch: one finger on empty space scrolls, on an item it drags; a stylus does nothing', (t) async {
      final far = chart().withRecords(FlowKind.item, [
        ...chart().items,
        _item('far', more: {'pos': [2400, 1600]}),
      ]);
      await pump(t, far);
      final s = state(t);
      final r = s.flowchart.nodes['a']!;
      await drag(t, onChart(t, r.center), const Offset(0, 40), kind: PointerDeviceKind.stylus);
      expect(box.commits, isEmpty);

      await drag(t, onChart(t, r.center), const Offset(0, 40), kind: PointerDeviceKind.touch);
      expect(box.commits, hasLength(1));
      expect(box.data.itemsById['a']!.pos, (r.left.round(), r.top.round() + 40));

      final before = state(t).flowchartScroll;
      final empty = state(t).flowchart.nodes['b']!.bottomRight + const Offset(300, 40);
      await drag(t, onChart(t, empty), const Offset(-150, -60), kind: PointerDeviceKind.touch);
      expect(state(t).flowchartScroll.dx, greaterThan(before.dx));
      expect(box.commits, hasLength(1), reason: 'scrolling commits nothing');
    });

    testWidgets('the read view takes no input', (t) async {
      await pump(t, chart(), editable: false);
      final s = state(t);
      final r = s.flowchart.nodes['a']!;
      await drag(t, onChart(t, r.center), const Offset(100, 0));
      await t.tapAt(onChart(t, r.center));
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(onChart(t, r.center));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('flow-view-timeline')), warnIfMissed: false);
      await t.pump();
      expect(box.commits, isEmpty);
      expect(s.selected, isEmpty);
      expect(find.byKey(const ValueKey('flow-node-editor')), findsNothing);
    });
  });
}
