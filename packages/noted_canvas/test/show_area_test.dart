// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// CanvasController.showArea: the view pans just enough to show an area.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  late CanvasController c;

  Future<PageCanvasState> open(WidgetTester t) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
        BoxRecord.create(
          id: 'b',
          typeId: 'gone.type',
          dataVersion: 1,
          bounds: Bounds(0, 0, 3000, 3000),
          data: RawJson.encode(''),
          snapshotText: 'b',
          rev: 'r',
        ),
      ),
      ModuleRegistry(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    return t.state<PageCanvasState>(find.byType(PageCanvas));
  }

  testWidgets('an area out of view comes in at the nearest edge, one in view moves nothing', (t) async {
    final canvas = await open(t);
    const top = CommandToolbar.height;
    final start = canvas.view!.offset;
    Future<Offset> moved(Rect area) async {
      final before = canvas.view!.offset;
      final did = c.showArea(area);
      await t.pump();
      final by = canvas.view!.offset - before;
      expect(did, by != Offset.zero);
      return by;
    }

    expect(await moved(const Rect.fromLTWH(500, 300, 1, 20)), Offset.zero);
    expect(await moved(const Rect.fromLTWH(500, 680, 1, 20)), Offset.zero, reason: 'at the edge is in view');
    expect(await moved(const Rect.fromLTWH(500, 700, 1, 20)), const Offset(0, -36));
    expect(await moved(const Rect.fromLTWH(1100, 300, 1, 20)), const Offset(-117, 0));
    expect(await moved(const Rect.fromLTWH(-10, top - 30, 1, 20)), const Offset(26, 46));
    expect(await moved(const Rect.fromLTWH(500, 800, 1, 5000)), Offset(0, top + 16 - 800), reason: 'its start');
    expect(canvas.view!.offset, isNot(start));
  });

  testWidgets('nothing moves while a finger is on the page, nor without a canvas', (t) async {
    final canvas = await open(t);
    final view = canvas.view;
    final finger = await t.startGesture(const Offset(500, 400));
    expect(c.showArea(const Rect.fromLTWH(500, 900, 1, 20)), isFalse);
    await finger.up();
    await t.pumpAndSettle();
    expect(canvas.view, view);
    await t.pumpWidget(const SizedBox());
    expect(c.showArea(const Rect.fromLTWH(500, 900, 1, 20)), isFalse);
  });
}
