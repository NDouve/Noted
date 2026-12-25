// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

// Undo and Redo by keyboard while a flow box has the focus: the page's steps, as
// the toolbar's buttons take them.
void main() {
  const codec = FlowCodec();

  late CanvasController c;
  late String id;
  FlowData saved() => codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  Future<FlowBoxViewState> pump(WidgetTester t, FlowView view) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    final box = commitBox(createBox(codec, const Bounds(40, 40, 900, 400)), codec, sampleFlow());
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module),
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    final s = t.state<FlowBoxViewState>(find.byType(FlowBoxView))..setView(view);
    await t.pumpAndSettle();
    return s;
  }

  // The keyboard in the box, without picking anything in it.
  Future<void> focusBox(WidgetTester t) async {
    final node = t.widgetList<Focus>(find.descendant(of: find.byType(FlowBoxView), matching: find.byType(Focus))).firstWhere(
      (f) => f.focusNode?.debugLabel == 'flow box',
    );
    node.focusNode!.requestFocus();
    await t.pump();
    expect(c.editingId, id);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key, {bool shift = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(key);
    if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  for (final view in FlowView.values) {
    testWidgets('Ctrl+Z, Ctrl+Y and Ctrl+Shift+Z step through the edits in the ${view.name}', (t) async {
      final s = await pump(t, view);
      final before = saved().itemsById['a']!.status;
      expect(before, isNot('done'));
      await focusBox(t);
      s.apply([FlowWireOp.setStatus(['a'], 'done')]);
      await t.pump();

      String? status() => saved().itemsById['a']!.status;
      await press(t, LogicalKeyboardKey.keyZ);
      expect(status(), before, reason: 'Ctrl+Z');
      await press(t, LogicalKeyboardKey.keyY);
      expect(status(), 'done', reason: 'Ctrl+Y');
      await press(t, LogicalKeyboardKey.keyZ);
      expect(status(), before);
      await press(t, LogicalKeyboardKey.keyZ, shift: true);
      expect(status(), 'done', reason: 'Ctrl+Shift+Z');
      expect(c.editingId, id, reason: 'the box keeps the keyboard');
    });
  }

  testWidgets('a status set by keyboard in the org chart is undone from the chart', (t) async {
    await pump(t, FlowView.orgChart);
    final chart = t.state<OrgChartViewState>(find.byType(OrgChartView));
    final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-org-chart')));
    await t.tapAt(r.localToGlobal(chart.contentToLocal(chart.layout.cards['a']!.center)));
    await t.pumpAndSettle();
    final before = saved().itemsById['a']!.status;
    await press(t, LogicalKeyboardKey.digit1);
    final after = saved().itemsById['a']!.status;
    expect(after, isNot(before));
    await press(t, LogicalKeyboardKey.keyZ);
    expect(saved().itemsById['a']!.status, before);
    await press(t, LogicalKeyboardKey.keyY);
    expect(saved().itemsById['a']!.status, after);
  });

  testWidgets('in an open title the keys are the text field\'s', (t) async {
    final s = await pump(t, FlowView.timeline);
    await focusBox(t);
    s.apply([FlowWireOp.setStatus(['a'], 'done')]);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(find.descendant(of: find.byType(FlowBoxView), matching: find.byType(EditableText)), findsOneWidget);
    await press(t, LogicalKeyboardKey.keyZ);
    expect(saved().itemsById['a']!.status, 'done', reason: 'no page step is undone under a draft');
  });
}
