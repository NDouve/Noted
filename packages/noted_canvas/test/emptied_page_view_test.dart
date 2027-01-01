// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Deleting a page's last box leaves the view where it is, so undo shows the box
// where it was (M-12).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.box';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => 'x';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

void main() {
  late CanvasController c;

  /// A page whose one box is far from the origin, where the view opens.
  Future<PageCanvasState> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final box = createBox(const _Codec(), const Bounds(3000, 2500, 300, 200));
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(const _Module(), isDefault: true),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c))));
    await t.pump();
    return t.state<PageCanvasState>(find.byType(PageCanvas));
  }

  Future<void> deleteOnly(WidgetTester t) async {
    c.delete(c.page.nodes.single.id);
    await t.pump();
    await t.pump();
    expect(c.page.nodes, isEmpty);
  }

  for (final scale in [1.0, 0.5, 2.0]) {
    testWidgets('deleting the only box and undoing keeps the view, at zoom $scale', (t) async {
      final s = await pump(t);
      s.zoomTo(scale);
      await t.pump();
      final before = s.view;
      await deleteOnly(t);
      c.undo();
      await t.pump();
      expect(c.page.nodes, hasLength(1));
      expect(s.view, before);
    });
  }

  testWidgets('Fit all on an emptied page goes to the origin', (t) async {
    final s = await pump(t);
    await deleteOnly(t);
    s.fitAll();
    await t.pump();
    expect(s.view, CanvasView.identity);
  });
}
