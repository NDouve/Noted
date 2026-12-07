// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

/// The flow codec with the org chart alone as its editor, so a page canvas
/// shows the org chart with its own header.
final class _OrgModule extends BoxModule<FlowData> {
  _OrgModule(this.flow);

  final FlowModule flow;

  @override
  BoxCodec<FlowData> get codec => const FlowCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<FlowData> box) =>
      OrgChartView(module: flow, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<FlowData> box) =>
      OrgChartView(module: flow, box: box, editable: false);
}

void main() {
  late FakeFlowBox box;
  late FlowModule module;

  Future<void> pump(WidgetTester t, {bool editable = true, FlowData? data}) async {
    t.view.physicalSize = const Size(1000, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    box = FakeFlowBox(data ?? sampleFlow(), readOnly: !editable);
    module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 900,
              height: 400,
              child: OrgChartView(module: module, box: box, editable: editable),
            ),
          ),
        ),
      ),
    );
  }

  OrgChartViewState state(WidgetTester t) => t.state<OrgChartViewState>(find.byType(OrgChartView));

  /// The global position of content point [content] on the chart.
  Offset onChart(WidgetTester t, Offset content) {
    final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-org-chart')));
    return r.localToGlobal(state(t).contentToLocal(content));
  }

  Offset cardCentre(WidgetTester t, String id) => onChart(t, state(t).layout.cards[id]!.center);

  Future<void> drag(WidgetTester t, Offset from, Offset to, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final g = await t.startGesture(from, kind: kind);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 10)!);
      await t.pump();
    }
    await g.up();
    await t.pump();
  }

  FlowItem itemOf(String id) => box.data.itemsById[id]!;

  testWidgets('the zoom control sits above the chart, never over a card', (t) async {
    await pump(t);
    final zoom = t.getRect(find.byKey(const ValueKey('flow-org-fit')));
    final chart = t.getRect(find.byKey(const ValueKey('flow-org-chart')));
    expect(zoom.bottom, lessThanOrEqualTo(chart.top));
    expect(t.getRect(find.byKey(const ValueKey('flow-org-zoom-in'))).right, lessThanOrEqualTo(chart.right));
  });

  testWidgets('dropping a card on another re-parents it, in one commit', (t) async {
    await pump(t);
    await drag(t, cardCentre(t, 'c'), cardCentre(t, 'a'));
    expect(box.commits, hasLength(1));
    expect(itemOf('c').parent, 'a');
    expect(itemOf('a').fields['x-keep'], [1, 2], reason: 'unknown keys survive');
    expect(state(t).layout.edges, contains((parent: 'a', child: 'c')));
  });

  testWidgets('dropping a card into its own subtree is refused by the move op', (t) async {
    await pump(t);
    await drag(t, cardCentre(t, 'b'), cardCentre(t, 'c'));
    expect(box.commits, isEmpty);
    expect(itemOf('b').fields.containsKey('parent'), isFalse);
    expect(itemOf('c').parent, 'b');
    expect(find.textContaining('inside it'), findsOneWidget, reason: 'the refusal names both ids');
  });

  testWidgets('dropping on empty space changes nothing', (t) async {
    await pump(t);
    final s = state(t);
    final empty = Offset(s.layout.contentWidth / 2, s.layout.contentHeight + 60);
    await drag(t, cardCentre(t, 'c'), onChart(t, empty));
    expect(box.commits, isEmpty);
  });

  testWidgets('collapse and expand a subtree: view state, never committed', (t) async {
    await pump(t);
    final s = state(t);
    await t.tapAt(onChart(t, s.layout.toggleOf('b')!));
    await t.pump();
    expect(s.collapsed, {'b'});
    expect(s.layout.cards.containsKey('c'), isFalse);
    expect(s.layout.hidden, {'b': 1});
    await t.tapAt(onChart(t, s.layout.toggleOf('b')!));
    await t.pump();
    expect(s.collapsed, isEmpty);
    expect(s.layout.cards.containsKey('c'), isTrue);
    expect(box.commits, isEmpty);
  });

  testWidgets('quick status: the badge menu and Ctrl+number', (t) async {
    await pump(t);
    await t.tapAt(onChart(t, state(t).layout.badgeOf('b')!.center));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('flow-status-item-done')).last);
    await t.pumpAndSettle();
    expect(itemOf('b').status, 'done');

    await t.tapAt(cardCentre(t, 'a') - const Offset(0, 16));
    await t.pump();
    expect(state(t).selected, {'a'});
    await t.sendKeyDownEvent(LogicalKeyboardKey.control);
    await t.sendKeyEvent(LogicalKeyboardKey.digit3);
    await t.sendKeyUpEvent(LogicalKeyboardKey.control);
    await t.pump();
    expect(itemOf('a').status, 'blocked');
    expect(module.focused.value, same(state(t)));
  });

  testWidgets('zoom inside the box: in, out and Fit', (t) async {
    await pump(t);
    final s = state(t);
    expect(s.scale, 1);
    await t.tap(find.byKey(const ValueKey('flow-org-zoom-in')));
    await t.pump();
    expect(s.scale, 1.25);
    await t.tap(find.byKey(const ValueKey('flow-org-zoom-out')));
    await t.tap(find.byKey(const ValueKey('flow-org-zoom-out')));
    await t.pump();
    expect(s.scale, closeTo(0.8, 1e-9));
    await t.tap(find.byKey(const ValueKey('flow-org-fit')));
    await t.pump();
    expect(s.scale, 1, reason: 'the small chart fits at 100%');
    expect(box.commits, isEmpty, reason: 'zoom is not saved');
  });

  testWidgets('touch: one finger on empty space scrolls, on a card it drags', (t) async {
    await pump(t);
    final s = state(t);
    s.setScale(2);
    await t.pump();
    final before = s.scroll.dy;
    expect(before, greaterThan(0), reason: 'zoomed about the centre, so scrolled down');
    // Left of the cards: empty space.
    final empty = onChart(t, Offset(orgPadding / 4, s.layout.contentHeight / 2));
    await drag(t, empty, empty + const Offset(0, 80), kind: PointerDeviceKind.touch);
    expect(s.scroll.dy, lessThan(before));
    expect(box.commits, isEmpty);
    await drag(t, cardCentre(t, 'c'), cardCentre(t, 'a'), kind: PointerDeviceKind.touch);
    expect(box.commits, hasLength(1));
    expect(itemOf('c').parent, 'a');
  });

  testWidgets('a stylus never reaches the box (the pen inks over it)', (t) async {
    await pump(t);
    await drag(t, cardCentre(t, 'c'), cardCentre(t, 'a'), kind: PointerDeviceKind.stylus);
    expect(box.commits, isEmpty);
  });

  testWidgets('the read view takes no input', (t) async {
    await pump(t, editable: false);
    final s = state(t);
    await drag(t, cardCentre(t, 'c'), cardCentre(t, 'a'));
    await t.tapAt(onChart(t, s.layout.badgeOf('b')!.center));
    await t.pump();
    expect(find.byKey(const ValueKey('flow-status-item-done')), findsNothing);
    expect(find.byKey(const ValueKey('flow-org-zoom-in')), findsNothing);
    expect(box.commits, isEmpty);
    expect(s.selected, isEmpty);
    expect(s.collapsed, isEmpty);
  });

  testWidgets('dotted reports links leave the tree as it was', (t) async {
    final data = sampleFlow();
    await pump(
      t,
      data: data.withRecords(FlowKind.link, [
        ...data.links,
        FlowLink(const {'id': 'r', 'from': 'a', 'to': 'c', 'kind': 'reports'}),
      ]),
    );
    final withReports = state(t).layout;
    expect(withReports.reports, [(linkId: 'r', from: 'a', to: 'c')]);
    expect(withReports.cards, layoutOrgChart(data).cards);
    expect(withReports.edges, layoutOrgChart(data).edges);
  });

  testWidgets('on a page, a re-parent is one undo step; a refusal adds none', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const codec = FlowCodec();
    final flow = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    final page = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, sampleFlow());
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(page),
      ModuleRegistry()..register(_OrgModule(flow)),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    FlowData saved() => codec.decode((c.page.node(page.id)! as BoxRecord).data!.decode(), 1);
    final s = t.state<OrgChartViewState>(find.byType(OrgChartView));
    expect(c.canUndo, isFalse);

    expect(s.reparent('b', 'c'), isFalse, reason: 'c is inside b');
    await t.pump();
    expect(c.canUndo, isFalse);

    expect(s.reparent('c', 'a'), isTrue);
    await t.pump();
    expect(saved().itemsById['c']!.parent, 'a');
    expect(c.canUndo, isTrue);

    s.toggleCollapsed('a');
    await t.pump();

    c.undo();
    await t.pump();
    expect(saved().itemsById['c']!.parent, 'b');
    expect(c.canUndo, isFalse, reason: 'the re-parent was one step, and collapse none');
  });
}
