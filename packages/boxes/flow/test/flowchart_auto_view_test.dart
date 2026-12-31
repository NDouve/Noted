// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Flowchart's Auto and Manual layout in the box: the header's controls,
// the first drag, Auto-arrange, pins and the undo steps they make.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';
import 'flow_test_support.dart';

FlowData chart({String layout = 'auto'}) => fflow(
  [fitem('a'), fitem('b'), fitem('c'), fitem('d')],
  [flink('l1', 'a', 'b'), flink('l2', 'a', 'c'), flink('l3', 'b', 'd'), flink('l4', 'c', 'd')],
  top: {'view': 'flow', 'layout': layout},
);

void main() {
  late FakeFlowBox box;

  Future<void> pump(WidgetTester t, FlowData data) async {
    t.view.physicalSize = const Size(1000, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    box = FakeFlowBox(data);
    final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 900, height: 400, child: FlowBoxView(module: module, box: box, editable: true)),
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

  Future<void> drag(WidgetTester t, Offset from, Offset by) async {
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(from + by * (i / 10));
      await t.pump();
    }
    await g.up();
    await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
  }

  testWidgets('the header shows the layout mode, and a tap on Manual layout switches to Auto without an undo step', (t) async {
    await pump(t, chart(layout: 'manual'));
    expect(find.text('Manual layout'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('flow-layout-toggle')));
    await t.pump();
    expect(box.data.layoutMode, FlowLayoutMode.auto);
    expect(find.text('Auto layout'), findsOneWidget);
    expect(box.commits, hasLength(1), reason: 'a presentation commit, like view and zoom');
  });

  testWidgets('the layout toggle is no undo step in either direction; Auto to Manual keeps every position', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const codec = FlowCodec();
    final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    final b = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, chart(layout: 'manual'));
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(b),
      ModuleRegistry()..register(module),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    FlowData saved() => codec.decode((c.page.node(b.id)! as BoxRecord).data!.decode(), 1);
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));

    s.setLayoutMode(FlowLayoutMode.auto);
    await t.pump();
    expect(saved().layoutMode, FlowLayoutMode.auto);
    expect(c.canUndo, isFalse, reason: 'switching to Auto is saved, not an undo step');
    s.setDirection(FlowDirection.lr);
    await t.pump();
    expect(saved().direction, FlowDirection.lr);
    expect(c.canUndo, isFalse, reason: 'a direction change is no undo step either');

    final drawn = s.flowchart.nodes;
    s.setLayoutMode(FlowLayoutMode.manual);
    await t.pump();
    expect(saved().layoutMode, FlowLayoutMode.manual);
    expect(c.canUndo, isFalse, reason: 'N14: a presentation commit like Auto, the positions equal the drawn ones');
    for (final e in drawn.entries) {
      expect(saved().itemsById[e.key]!.pos, (e.value.left.round(), e.value.top.round()), reason: '${e.key} did not jump');
    }
  });

  testWidgets('the first drag in an Auto box switches to Manual in one commit, and no other item jumps', (t) async {
    await pump(t, chart());
    final s = state(t);
    final before = s.flowchart.nodes;
    expect(box.data.layoutMode, FlowLayoutMode.auto);
    final from = before['d']!.center;
    await drag(t, onChart(t, from), const Offset(0, 120));
    expect(box.commits, hasLength(1));
    expect(box.data.layoutMode, FlowLayoutMode.manual);
    final after = s.flowchart.nodes;
    for (final id in ['a', 'b', 'c']) {
      expect(after[id], before[id], reason: '$id is drawn where it was');
    }
    expect(after['d']!.top, before['d']!.top + 120);
    expect(box.data.itemsById['d']!.pos, (before['d']!.left.round(), before['d']!.top.round() + 120));
    expect(find.text('Manual layout'), findsOneWidget);
  });

  testWidgets('a drag in a Manual box moves only the dragged item (regression guard)', (t) async {
    await pump(t, chart(layout: 'manual').withRecords(FlowKind.item, [
      for (final i in chart().items) i.withFields({'pos': [(i.id.codeUnitAt(0) - 97) * 200, 0]}) as FlowItem,
    ]));
    final s = state(t);
    final r = s.flowchart.nodes['a']!;
    await drag(t, onChart(t, r.center), const Offset(30, 90));
    expect(box.commits, hasLength(1));
    expect(box.data.itemsById['b']!.pos, (200, 0), reason: 'only the dragged item is written');
    expect(box.data.itemsById['a']!.pos, (r.left.round() + 30, r.top.round() + 90));
  });

  testWidgets('a double-click on empty space in an Auto box adds an item with no pos', (t) async {
    await pump(t, chart());
    final s = state(t);
    final empty = s.flowchart.bounds.bottomRight - const Offset(60, 60);
    final at = onChart(t, empty);
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump();
    expect(box.data.items, hasLength(5));
    expect(box.data.items.firstWhere((i) => !'abcd'.contains(i.id)).pos, isNull);
    await t.pump(const Duration(milliseconds: 500));
  });

  group('Auto-arrange', () {
    testWidgets('is disabled in Auto, with the reason; a tap does nothing', (t) async {
      await pump(t, chart());
      expect(state(t).autoArrangeBlocked, 'Already laid out automatically');
      await t.tap(find.byKey(const ValueKey('flow-arrange')));
      await t.pump();
      expect(box.commits, isEmpty);
      expect(find.byTooltip('Already laid out automatically'), findsOneWidget);
    });

    testWidgets('its label, button flag, tap and tooltip are on one node', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, chart(layout: 'manual'));
      expect(
        t.getSemantics(find.byKey(const ValueKey('flow-arrange'))),
        isSemantics(label: 'Auto-arrange', tooltip: 'Auto-arrange', isButton: true, hasTapAction: true),
      );
      handle.dispose();
    });

    testWidgets('in Manual it writes the computed position of every unpinned item, as one commit', (t) async {
      final data = chart(layout: 'manual').withRecords(FlowKind.item, [
        for (final i in chart().items) i.withFields({'pos': [700 - i.id.codeUnitAt(0), 300]}) as FlowItem,
      ]);
      await pump(t, data.withRecords(FlowKind.item, [
        for (final i in data.items) i.id == 'b' ? i.withFields({'pin': true}) as FlowItem : i,
      ]));
      expect(state(t).autoArrangeBlocked, isNull);
      final pinned = box.data.itemsById['b']!.pos;
      await t.tap(find.byKey(const ValueKey('flow-arrange')));
      await t.pump();
      expect(box.commits, hasLength(1));
      expect(box.data.layoutMode, FlowLayoutMode.manual);
      expect(box.data.itemsById['b']!.pos, pinned, reason: 'a pinned item does not move');
      expect(box.data.itemsById['a']!.pos, isNot((700 - 'a'.codeUnitAt(0), 300)));
    });

    testWidgets('the command is enabled by the box\'s state and is one undo step', (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      const codec = FlowCodec();
      final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      final data = chart(layout: 'manual').withRecords(FlowKind.item, [
        for (final i in chart().items) i.withFields({'pos': [i.id.codeUnitAt(0), 300]}) as FlowItem,
      ]);
      final b = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, data);
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(b),
        ModuleRegistry()..register(module),
      );
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
      await t.pump();
      FlowData saved() => codec.decode((c.page.node(b.id)! as BoxRecord).data!.decode(), 1);
      final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView));
      expect(c.canUndo, isFalse);
      s.autoArrange();
      await t.pump();
      expect(saved().itemsById['a']!.pos, isNot((data.itemsById['a']!.pos)));
      expect(saved().layoutMode, FlowLayoutMode.manual);
      c.undo();
      await t.pump();
      expect(saved(), data);
      expect(c.canUndo, isFalse, reason: 'one step restores every position');
    });
  });


  group('a drill-down Flowchart (review: R-2)', () {
    // A phase with one linked child, and four unrelated items: alone the pair
    // is laid out differently from the whole.
    FlowData drilled() => fflow(
      [
        fitem('p'),
        fitem('q', more: {'parent': 'p'}),
        for (final id in ['u1', 'u2', 'u3', 'u4']) fitem(id),
      ],
      [flink('l1', 'p', 'q')],
      top: {'view': 'flow', 'layout': 'auto'},
    );

    testWidgets('the layout toggle to Manual keeps every shown item where it is drawn', (t) async {
      await pump(t, drilled());
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final drawn = s.flowchart.nodes;
      expect(drawn.keys.toSet(), {'p', 'q'});
      s.setLayoutMode(FlowLayoutMode.manual);
      await t.pump();
      expect(box.data.layoutMode, FlowLayoutMode.manual);
      for (final id in ['p', 'q']) {
        expect(box.data.itemsById[id]!.pos, (drawn[id]!.left.round(), drawn[id]!.top.round()), reason: '$id did not jump');
      }
      expect(s.flowchart.nodes, drawn, reason: 'the drill-down still draws the same');
      expect(box.data.items.where((i) => i.pos == null), isEmpty, reason: 'every item has a place');
    });

    testWidgets('the first drag lands where it is dropped, and the other shown item stays', (t) async {
      await pump(t, drilled());
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final before = s.flowchart.nodes;
      await drag(t, onChart(t, before['q']!.center), const Offset(0, 120));
      expect(box.data.layoutMode, FlowLayoutMode.manual);
      final after = s.flowchart.nodes;
      expect(after['p'], before['p']);
      expect(after['q']!.top, before['q']!.top + 120);
      expect(after['q']!.left, before['q']!.left);
    });

    testWidgets('after the drill-down ends the hidden items sit clear of the shown ones, which have not moved (review: hidden block)', (t) async {
      // The hidden items come first in the whole layout, so they are placed where the shown block is.
      await pump(t, fflow([for (final id in ['a1', 'a2', 'a3', 'a4']) fitem(id), fitem('p'), fitem('q', more: {'parent': 'p'})], [flink('l1', 'p', 'q')], top: {'view': 'flow', 'layout': 'auto'}));
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final before = s.flowchart.nodes;
      await drag(t, onChart(t, before['q']!.center), const Offset(0, 120));
      final shownNow = Map.of(s.flowchart.nodes);
      s.clearScope();
      await t.pump();
      expect(s.flowchart.nodes.keys.toSet(), {'p', 'q', 'a1', 'a2', 'a3', 'a4'});
      expect(s.flowchart.nodes['p'], shownNow['p']);
      expect(s.flowchart.nodes['q'], shownNow['q']);
      expect(nodesOverlap(s.flowchart), isFalse, reason: 'no two boxes overlap');
    });
  });

  group('a Manual box saves a place for every item without one (B2, N2)', () {
    Future<void> rightClick(WidgetTester t, Offset at) async {
      final g = await t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
      await g.up();
      await t.pumpAndSettle();
    }

    FlowData manualDrill(List<String> hidden) => fflow(
      [for (final id in hidden) fitem(id), fitem('p'), fitem('q', more: {'parent': 'p'})],
      [flink('l1', 'p', 'q')],
      top: {'view': 'flow', 'layout': 'manual'},
    );

    testWidgets('N2: dragging one of two items without a pos leaves the other where it is drawn', (t) async {
      await pump(t, fflow([fitem('a'), fitem('b')], const [], top: {'view': 'flow', 'layout': 'manual'}));
      final s = state(t);
      final before = Map.of(s.flowchart.nodes);
      await drag(t, onChart(t, before['a']!.center), const Offset(0, 20));
      expect(box.commits, hasLength(1), reason: 'one undo step');
      expect(s.flowchart.nodes['b'], before['b'], reason: 'b did not jump');
      expect(s.flowchart.nodes['a'], before['a']!.shift(const Offset(0, 20)));
      expect(nodesOverlap(s.flowchart), isFalse);
    });

    testWidgets('B2: pinning p in a drill-down, then ending it, leaves no two boxes on each other', (t) async {
      await pump(t, manualDrill(['a1', 'a2']));
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final shown = Map.of(s.flowchart.nodes);
      expect(shown.keys.toSet(), {'p', 'q'});
      await rightClick(t, onChart(t, shown['p']!.center));
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      expect(box.data.itemsById['p']!.pinned, isTrue);
      expect(s.flowchart.nodes, shown, reason: 'the drill-down still draws the same');
      expect(box.commits, hasLength(1), reason: 'one undo step');
      s.clearScope();
      await t.pump();
      expect(s.flowchart.nodes.keys.toSet(), {'a1', 'a2', 'p', 'q'});
      expect(s.flowchart.nodes['p'], shown['p']);
      expect(s.flowchart.nodes['q'], shown['q']);
      expect(nodesOverlap(s.flowchart), isFalse, reason: 'a1, a2, p and q are apart');
    });

    testWidgets('a hidden item without a pos gets one clear of the shown items when a drill-down is pinned', (t) async {
      await pump(t, manualDrill(['h']));
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final shown = Map.of(s.flowchart.nodes);
      await rightClick(t, onChart(t, shown['q']!.center));
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      final h = box.data.itemsById['h']!;
      expect(h.pos, isNotNull, reason: 'the hidden item saves a place');
      final hidden = Rect.fromLTWH(h.pos!.$1.toDouble(), h.pos!.$2.toDouble(), flowNodeWidth, flowNodeHeight);
      for (final r in shown.values) {
        expect(hidden.overlaps(r), isFalse, reason: 'h is clear of $r');
      }
    });

    testWidgets('a drag in a drill-down saves the hidden items clear of the shown ones', (t) async {
      await pump(t, manualDrill(['a1', 'a2']));
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      final shown = Map.of(s.flowchart.nodes);
      await drag(t, onChart(t, shown['q']!.center), const Offset(0, 60));
      s.clearScope();
      await t.pump();
      expect(s.flowchart.nodes['p'], shown['p']);
      expect(s.flowchart.nodes['q'], shown['q']!.shift(const Offset(0, 60)));
      expect(nodesOverlap(s.flowchart), isFalse);
    });

    // Partly positioned charts (a Manual drag used to save only the dragged
    // item): what is hidden in a drill-down stays where it is (review B4).
    FlowData partly({Map<String, Object?> h = const {}, List<FlowItem> more = const []}) => fflow(
      [
        fitem('h', more: h),
        ...more,
        fitem('p', more: {'pos': [400, 300]}),
        fitem('q', more: {'parent': 'p', 'pos': [400, 420]}),
      ],
      [flink('l1', 'p', 'q')],
      top: {'view': 'flow', 'layout': 'manual'},
    );

    Future<void> drillAndDragP(WidgetTester t) async {
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      await drag(t, onChart(t, s.flowchart.nodes['p']!.center), const Offset(0, 20));
      s.clearScope();
      await t.pump();
    }

    testWidgets('a drag of positioned items in a drill-down leaves a hidden item without a pos alone', (t) async {
      await pump(t, partly());
      final before = state(t).flowchart.nodes['h'];
      await drillAndDragP(t);
      expect(box.data.itemsById['h']!.pos, isNull);
      expect(state(t).flowchart.nodes['h'], before);
      expect(box.data.itemsById['p']!.pos, (400, 320));
    });

    testWidgets('a hidden item that is still selected does not move with a drag in a drill-down', (t) async {
      await pump(t, partly(h: {'pos': [0, 0]}));
      final s = state(t);
      await t.tapAt(onChart(t, s.flowchart.nodes['h']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.tapAt(onChart(t, s.flowchart.nodes['p']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(s.selected, {'h', 'p'});
      await drillAndDragP(t);
      expect(box.data.itemsById['h']!.pos, (0, 0));
      expect(box.data.itemsById['p']!.pos, (400, 320));
    });

    test('the hidden items without a pos are saved clear of the hidden ones that have one', () {
      // q has no pos, so a drag in the drill-down saves every place.
      final bare = fflow(
        [fitem('h'), fitem('p', more: {'pos': [0, 0]}), fitem('q', more: {'parent': 'p'})],
        const [],
        top: {'view': 'flow', 'layout': 'manual'},
      );
      Map<String, (int, int)> placed(FlowData d) =>
          flowMaterializedPositions(d, layoutFlowchart(d), shown: layoutFlowchart(d, only: {'p', 'q'}), moving: {'p'}, shift: const Offset(0, 20));
      final at = placed(bare)['h']!;
      final d = bare.withRecords(FlowKind.item, [fitem('g', more: {'pos': [at.$1, at.$2]}), ...bare.items]);
      final got = placed(d);
      expect(got.containsKey('g'), isFalse, reason: 'g has a pos and is hidden');
      Rect rect((int, int) p) => Rect.fromLTWH(p.$1.toDouble(), p.$2.toDouble(), flowNodeWidth, flowNodeHeight);
      expect(rect(got['h']!).overlaps(rect(at)), isFalse);
    });

    testWidgets('pinning in a drill-down leaves a hidden item that is still selected alone', (t) async {
      await pump(t, partly(more: [fitem('a')]));
      final s = state(t);
      await t.tapAt(onChart(t, s.flowchart.nodes['h']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.tapAt(onChart(t, s.flowchart.nodes['p']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(s.selected, {'h', 'p'});
      s.drill('p', FlowView.flowchart);
      await t.pump();
      await rightClick(t, onChart(t, s.flowchart.nodes['p']!.center));
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      expect(box.data.itemsById['p']!.pinned, isTrue);
      expect(box.data.itemsById['h']!.pinned, isFalse);
    });

    testWidgets('two linked items on one place, a third touching them: the link has a route and the chart paints', (t) async {
      await pump(
        t,
        fflow(
          [fitem('a', more: {'pos': [0, 0]}), fitem('b', more: {'pos': [0, 0]}), fitem('c', more: {'pos': [flowNodeWidth.round(), 0]})],
          [flink('l1', 'a', 'b')],
          top: {'view': 'flow', 'layout': 'manual'},
        ),
      );
      expect(t.takeException(), isNull);
      expect(state(t).flowchart.edges.single.points.length, greaterThan(1));
    });

    testWidgets('Delete in a drill-down keeps a hidden item that is still selected', (t) async {
      await pump(t, partly(more: [fitem('a')]));
      final s = state(t);
      await t.tapAt(onChart(t, s.flowchart.nodes['h']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.tapAt(onChart(t, s.flowchart.nodes['p']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(s.selected, {'h', 'p'});
      s.drill('p', FlowView.flowchart);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(box.data.itemsById.keys, isNot(contains('p')));
      expect(box.data.itemsById.keys, contains('h'));
    });

    testWidgets('a drill-down starts with no hidden item focused or selected', (t) async {
      await pump(t, partly(more: [fitem('a')]));
      final s = state(t);
      await t.tapAt(onChart(t, s.flowchart.nodes['h']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      expect(s.selected, {'h'});
      s.drill('p', FlowView.timeline);
      await t.pump();
      expect(s.selected, isEmpty);
      final before = box.data;
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await t.pump();
      expect(box.data.toJson(), before.toJson(), reason: 'h was not indented or moved');
    });

    testWidgets('deleting the drilled phase selects nothing, so a second Delete removes nothing', (t) async {
      await pump(t, partly(more: [fitem('a')]));
      final s = state(t);
      s.drill('p', FlowView.flowchart);
      await t.pump();
      await t.tapAt(onChart(t, s.flowchart.nodes['p']!.topLeft + const Offset(20, 10)));
      await t.pump(const Duration(milliseconds: 400));
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(box.data.itemsById.keys, isNot(contains('p')));
      expect(s.selected, isEmpty);
      final left = box.data.itemsById.keys.toSet();
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pumpAndSettle();
      expect(box.data.itemsById.keys.toSet(), left);
    });

    test('two linked items on one place draw a visible link', () {
      final d = fflow(
        [fitem('a', more: {'pos': [0, 0]}), fitem('b', more: {'pos': [0, 0]})],
        [flink('l1', 'a', 'b')],
        top: {'view': 'flow', 'layout': 'manual'},
      );
      expect(layoutFlowchart(d).edges.single.points.toSet().length, greaterThan(1));
    });
  });
  group('pin', () {
    Future<void> rightClick(WidgetTester t, Offset at) async {
      final g = await t.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
      await g.up();
      await t.pumpAndSettle();
    }

    testWidgets('Pin and Unpin are offered in Manual only, and write pin', (t) async {
      await pump(t, chart(layout: 'manual'));
      final r = state(t).flowchart.nodes['a']!;
      await rightClick(t, onChart(t, r.center));
      expect(find.byKey(const ValueKey('flow-pin')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-unpin')), findsNothing);
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      expect(box.data.itemsById['a']!.pinned, isTrue);
      await rightClick(t, onChart(t, r.center));
      expect(find.byKey(const ValueKey('flow-unpin')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-pin')), findsNothing);
      await t.tap(find.byKey(const ValueKey('flow-unpin')));
      await t.pumpAndSettle();
      expect(box.data.itemsById['a']!.fields.containsKey('pin'), isFalse);
    });

    testWidgets('pinning an item without a pos saves where it is drawn, so Auto-arrange leaves it there (R-1)', (t) async {
      final data = fflow([fitem('a'), fitem('b')], const [], top: {'view': 'flow', 'layout': 'manual'});
      await pump(t, data);
      final s = state(t);
      final drawn = Map.of(s.flowchart.nodes);
      await rightClick(t, onChart(t, drawn['b']!.center));
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      final b = box.data.itemsById['b']!;
      expect(b.pinned, isTrue);
      expect(b.pos, (drawn['b']!.left.round(), drawn['b']!.top.round()));
      expect(box.data.itemsById['a']!.pos, (drawn['a']!.left.round(), drawn['a']!.top.round()), reason: 'the others save their drawn place too');
      s.autoArrange();
      await t.pump();
      expect(box.data.itemsById['b']!.pos, b.pos, reason: 'the pinned item did not move');
      expect(nodesOverlap(s.flowchart), isFalse, reason: 'nothing sits on the pinned item');
    });

    testWidgets('pinning the first of two unpositioned items keeps the other where it is drawn (review round 2: R-1)', (t) async {
      final data = fflow([fitem('a'), fitem('b')], const [], top: {'view': 'flow', 'layout': 'manual'});
      await pump(t, data);
      final s = state(t);
      final drawn = Map.of(s.flowchart.nodes);
      await rightClick(t, onChart(t, drawn['a']!.center));
      await t.tap(find.byKey(const ValueKey('flow-pin')));
      await t.pumpAndSettle();
      expect(box.data.itemsById['a']!.pinned, isTrue);
      expect(s.flowchart.nodes['b'], drawn['b'], reason: 'b did not move onto a');
      expect(s.flowchart.nodes['a'], drawn['a']);
      expect(nodesOverlap(s.flowchart), isFalse);
      expect(box.commits, hasLength(1), reason: 'one commit');
    });

    testWidgets('an Auto box offers neither (regression guard)', (t) async {
      await pump(t, chart());
      await rightClick(t, onChart(t, state(t).flowchart.nodes['a']!.center));
      expect(find.byKey(const ValueKey('flow-shape-box')), findsOneWidget);
      expect(find.byKey(const ValueKey('flow-pin')), findsNothing);
      expect(find.byKey(const ValueKey('flow-unpin')), findsNothing);
    });
  });

  testWidgets('the direction menu lists Auto, Left to right and Top down, and saves the pick', (t) async {
    await pump(t, chart());
    await t.tap(find.byKey(const ValueKey('flow-direction')));
    await t.pumpAndSettle();
    for (final d in FlowDirection.values) {
      expect(find.byKey(ValueKey('flow-direction-${d.value}')), findsOneWidget);
    }
    await t.tap(find.byKey(const ValueKey('flow-direction-tb')));
    await t.pumpAndSettle();
    expect(box.data.direction, FlowDirection.tb);
    expect(state(t).flowchart.direction, FlowDirection.tb);
    final r = state(t).flowchart.nodes;
    expect(r['a']!.top, lessThan(r['b']!.top));
  });
}
