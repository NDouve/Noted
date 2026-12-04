// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Zoom on a page wider than ten screens, after Fit all took it below the
/// manual minimum.

class _Scale implements CanvasCommandTarget {
  _Scale(this.scale, this.controller);
  @override
  final CanvasController controller;
  @override
  final CanvasToolSelection tools = CanvasToolSelection();
  @override
  bool get isReadOnly => false;
  @override
  bool get isFindOpen => false;
  @override
  AttachmentStore? get attachments => null;
  @override
  Offset? get viewCentre => null;
  @override
  CommandInvocation? get invocation => null;
  @override
  Future<void> Function()? get exportBoxHandler => null;
  @override
  final double scale;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

BoxRecord _box(String id, double x) => BoxRecord.create(
  id: id,
  typeId: 'vendor.alien',
  dataVersion: 1,
  bounds: Bounds(x, 0, 300, 200),
  data: RawJson.parse('{"n": 1}'),
  snapshotText: id,
  rev: 'r',
);

const Offset bar = Offset(0, CommandToolbar.height);

void main() {
  PageCanvasState state(WidgetTester t) =>
      t.state<PageCanvasState>(find.byType(PageCanvas));
  CanvasView view(WidgetTester t) => state(t).view!;

  Future<void> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    page = page.insertNode(_box('a', 0)).insertNode(_box('b', 30000));
    final c = CanvasController(page, ModuleRegistry(), onChanged: (_) {});
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pump();
    state(t).fitAll();
    await t.pump();
  }

  testWidgets('Fit all on a wide page goes below the manual minimum', (t) async {
    await pump(t);
    expect(view(t).scale, lessThan(canvasMinScale));
    final size = t.getSize(find.byType(LayoutBuilder).last);
    final seen = view(t).visible(size);
    expect(seen.left, lessThanOrEqualTo(0));
    expect(seen.right, greaterThanOrEqualTo(30300));
  });

  testWidgets('Ctrl+wheel out does nothing there; in works', (
    t,
  ) async {
    await pump(t);
    final fit = view(t);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(pointer.hover(bar + const Offset(600, 300)));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendEventToBinding(pointer.scroll(const Offset(0, 200)));
    await t.pump();
    expect(view(t), fit);
    await t.sendEventToBinding(pointer.scroll(const Offset(0, -60)));
    await t.pump();
    expect(view(t).scale, greaterThan(fit.scale));
    expect(view(t).scale, lessThan(canvasMinScale));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  });

  testWidgets('a pinch can return to where it started, never further out', (
    t,
  ) async {
    await pump(t);
    final fit = view(t);
    Future<TestGesture> finger(int id, Offset p) =>
        t.startGesture(bar + p, pointer: id, kind: PointerDeviceKind.touch);
    final a = await finger(1, const Offset(550, 300));
    final b = await finger(2, const Offset(650, 300));
    await a.moveTo(bar + const Offset(500, 300));
    await b.moveTo(bar + const Offset(700, 300));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale * 2, 1e-9));
    await a.moveTo(bar + const Offset(550, 300));
    await b.moveTo(bar + const Offset(650, 300));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale, 1e-9));
    await a.moveTo(bar + const Offset(590, 300));
    await b.moveTo(bar + const Offset(610, 300));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale, 1e-9));
    await a.up();
    await b.up();
  });

  testWidgets('a trackpad pinch returns to its start scale, not further out', (
    t,
  ) async {
    await pump(t);
    final fit = view(t);
    final pointer = TestPointer(2, PointerDeviceKind.trackpad);
    const focal = Offset(600, 300);
    await t.sendEventToBinding(pointer.panZoomStart(bar + focal));
    await t.sendEventToBinding(pointer.panZoomUpdate(bar + focal, scale: 2));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale * 2, 1e-9));
    await t.sendEventToBinding(pointer.panZoomUpdate(bar + focal, scale: 1));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale, 1e-9));
    await t.sendEventToBinding(pointer.panZoomUpdate(bar + focal, scale: 0.5));
    await t.pump();
    expect(view(t).scale, closeTo(fit.scale, 1e-9));
    await t.sendEventToBinding(pointer.panZoomEnd());
  });

  testWidgets('the readout button keeps its width as the text changes', (
    t,
  ) async {
    await pump(t);
    double width() => t.getSize(find.ancestor(
          of: find.textContaining('%'),
          matching: find.byType(OutlinedButton),
        )).width;
    final atFit = width();
    state(t).zoomTo(0.5);
    await t.pump();
    await t.pump();
    final w50 = width();
    state(t).zoomTo(4);
    await t.pump();
    await t.pump();
    expect(width(), atFit);
    expect(w50, atFit);
  });

  test('the readout shows a decimal below 1% and picks it by rounding', () {
    final controller = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
      ModuleRegistry(),
    );
    addTearDown(controller.dispose);
    String text(double s) => buildCanvasCommands(_Scale(s, controller))
        .firstWhere((c) => c.id == CanvasCommands.zoomReset)
        .text!();
    expect(text(1), '100%');
    expect(text(0.03), '3%');
    expect(text(0.0104), '1%');
    expect(text(0.00996), '1%');
    expect(text(0.0096), '1%');
    expect(text(0.0094), '0.9%');
    expect(text(0.005), '0.5%');
  });
}
