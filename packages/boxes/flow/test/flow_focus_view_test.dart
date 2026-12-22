// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A flow box in Focus view keeps its view state and a cell's unsubmitted draft.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

void main() {
  const codec = FlowCodec();
  final cell = find.byKey(const ValueKey('flow-cell-editor'));
  late CanvasController c;
  late String id;

  FlowItem item() => codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1).itemsById['a']!;

  // The title cell of item `a` open with 'Typed draft' in it.
  Future<FlowBoxViewState> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final box = commitBox(createBox(codec, const Bounds(0, 0, 1000, 500)), codec, sampleFlow());
    id = box.id;
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday)),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    final at = t.getCenter(find.byKey(const ValueKey('flow-cell-a-title')));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(cell, 'Typed draft');
    await t.pump();
    expect(item().title, 'Design');
    return t.state(find.byType(FlowBoxView));
  }

  String draft(WidgetTester t) => t.widget<TextField>(cell).controller!.text;

  testWidgets('a cell\'s draft survives entering and leaving, by the strip\'s button too', (t) async {
    final state = await pump(t);
    expect(c.enterFocusView(id), isTrue);
    await t.pump();
    await t.pump();
    expect(t.state(find.byType(FlowBoxView)), same(state));
    expect(draft(t), 'Typed draft');
    expect(item().title, 'Design', reason: 'nothing is committed');
    await t.tap(find.byKey(const ValueKey('leave-focus-view')), kind: PointerDeviceKind.mouse);
    await t.pump();
    expect(c.focusViewId, isNull);
    expect(t.state(find.byType(FlowBoxView)), same(state));
    expect(draft(t), 'Typed draft');
    expect(item().title, 'Design');
    expect(c.canUndo, isFalse);
    c.commitOpenEditors();
    await t.pump();
    expect(item().title, 'Typed draft');
    c.undo();
    expect(item().title, 'Design');
    expect(c.canUndo, isFalse);
  });

  testWidgets('the box deleted by sync while a cell holds a draft: kept with it, and flagged', (t) async {
    await pump(t);
    c.enterFocusView(id);
    await t.pump();
    c.applyExternal(c.page.removeNode(id), save: false);
    await t.pump();
    expect(item().title, 'Typed draft');
    expect((c.page.node(id)! as BoxRecord).conflicts.single.deleted, isTrue);
    expect(c.focusViewId, id);
  });
}
