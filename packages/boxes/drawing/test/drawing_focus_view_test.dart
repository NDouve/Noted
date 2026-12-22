// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A drawing in Focus view: the pen and the eraser work in it at the same
// content points, and never in a drawing that is hidden.

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Stroke _line(String id, double y) => Stroke(
  id: id,
  points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]),
  t0: 0,
);

void main() {
  const codec = DrawingCodec();
  late DrawingModule module;
  late CanvasController c;
  late CanvasToolSelection tools;
  late Offset origin;
  final key = GlobalKey<PageCanvasState>();

  BoxRecord drawing(String id, Bounds at, {bool sealed = false}) {
    final box = commitBox(createBox(codec, at).withId(id), codec, DrawingData(strokes: [_line('s-$id', 50), _line('t-$id', 180)]));
    return sealed ? box.withSeal(BoxSeal(rev: box.rev, at: 1, by: 'steward')) : box;
  }

  // `under` lies below `shown`, and `over` covers it.
  Future<void> pump(WidgetTester t, {bool sealed = false}) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    module = DrawingModule();
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final b in [
      drawing('shown', const Bounds(100, 100, 200, 200), sealed: sealed),
      drawing('over', const Bounds(100, 100, 200, 200)),
    ]) {
      page = page.insertNode(b);
    }
    c = CanvasController(page, ModuleRegistry()..register(module));
    tools = CanvasToolSelection();
    addTearDown(tools.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(key: key, controller: c, tools: tools),
        ),
      ),
    );
    await t.pump();
    expect(c.enterFocusView('shown'), isTrue);
    await t.pump();
    await t.pump();
    origin = t.getTopLeft(find.byKey(PageCanvas.overlayKey));
  }

  DrawingData dataOf(String id) => codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  Future<void> drag(WidgetTester t, List<Offset> points, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    Offset at(Offset p) => origin + key.currentState!.view!.toScreen(p);
    final g = await t.startGesture(at(points.first), kind: kind);
    for (final p in points.skip(1)) {
      await g.moveTo(at(p));
    }
    await g.up();
    await t.pump();
  }

  testWidgets('the pen draws in the shown drawing, where it touches, even when a hidden one lies over it', (t) async {
    await pump(t);
    final over = c.page.node('over');
    tools.select(module.pen);
    await t.pump();
    const line = [Offset(120, 240), Offset(160, 250), Offset(200, 260), Offset(260, 240)];
    await drag(t, line);
    expect(c.page.nodes, hasLength(2), reason: 'no new box');
    expect(identical(c.page.node('over'), over), isTrue);
    final data = dataOf('shown');
    expect(data.strokes, hasLength(3));
    final box = c.page.node('shown')! as BoxRecord;
    final frame = DrawingFrame(box.bounds.rect, data, module.scrollOf('shown').value);
    final s = data.strokes.last;
    for (var i = 0; i < line.length; i++) {
      expect((frame.toPage(Offset(s.x(i), s.y(i))) - line[i]).distance, lessThan(0.1), reason: 'point $i');
    }
    expect(c.focusViewId, 'shown');
    c.undo();
    expect(dataOf('shown').strokes, hasLength(2));
  });

  testWidgets('a stroke that starts beside the drawing still goes into it', (t) async {
    await pump(t);
    tools.select(module.pen);
    await t.pump();
    await drag(t, const [Offset(20, 150), Offset(150, 150), Offset(200, 160)]);
    expect(c.page.nodes, hasLength(2));
    expect(dataOf('shown').strokes, hasLength(3));
    expect(c.focusViewId, 'shown');
  });

  testWidgets('the eraser touches only the shown drawing', (t) async {
    await pump(t);
    final over = c.page.node('over');
    tools.select(module.eraser);
    await t.pump();
    await drag(t, const [Offset(200, 130), Offset(200, 150), Offset(200, 170)]);
    expect(dataOf('shown').strokes.map((s) => s.id), ['t-shown']);
    expect(identical(c.page.node('over'), over), isTrue);
  });

  testWidgets('a sealed drawing takes no stroke, and none goes elsewhere', (t) async {
    await pump(t, sealed: true);
    final page = c.page;
    tools.select(module.pen);
    await t.pump();
    await drag(t, const [Offset(120, 240), Offset(200, 260)]);
    expect(identical(c.page, page), isTrue);
    expect(c.focusViewId, 'shown');
  });

  testWidgets('leaving during a stroke keeps its ink', (t) async {
    await pump(t);
    tools.select(module.pen);
    await t.pump();
    Offset at(Offset p) => origin + key.currentState!.view!.toScreen(p);
    final g = await t.startGesture(at(const Offset(120, 240)), kind: PointerDeviceKind.mouse);
    await g.moveTo(at(const Offset(200, 250)));
    c.leaveFocusView();
    await t.pump();
    await g.up();
    await t.pump();
    expect(dataOf('shown').strokes, hasLength(3));
    expect(key.currentState!.toolSession, isNull);
  });
}
