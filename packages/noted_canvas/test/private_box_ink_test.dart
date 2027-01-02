// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Ink that starts in a box that shows private text is refused, whichever tool makes
/// it (0024). The canvas asks the box type each time.

class _Codec extends BoxCodec<String> {
  const _Codec(this.typeId);
  @override
  final String typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Tool extends CanvasTool {
  _Tool(this.id, this.stylusRole);
  @override
  final String id;
  @override
  final StylusRole stylusRole;
  int started = 0;
  @override
  String get label => id;
  @override
  IconData get icon => Icons.edit;
  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) {
    started++;
    return null;
  }
}

class _Module extends BoxModule<String> {
  _Module(this.typeId, this.tools);
  /// The boxes that show private text, each with its editor.
  final Map<String, Object> editors = {};
  final List<String> locked = [];
  @override
  ({Object origin, VoidCallback lock})? privateEditor(CanvasController canvas, String id) =>
      editors[id] == null ? null : (origin: editors[id]!, lock: () => locked.add(id));
  final String typeId;
  @override
  final List<CanvasTool> tools;
  @override
  BoxCodec<String> get codec => _Codec(typeId);
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

BoxRecord _box(String id, Bounds at) => BoxRecord.create(
  id: id,
  typeId: 'test.text',
  dataVersion: 1,
  bounds: at,
  data: RawJson.encode(id),
  snapshotText: id,
  rev: 'r',
);

void main() {
  late _Module text;
  CanvasController controllerOf(List<CanvasTool> tools) => CanvasController(
    NotedPage.create(
      PageMeta.create(id: 'p', title: '', order: 0),
    ).insertNode(_box('a', const Bounds(100, 100, 200, 100))).insertNode(_box('b', const Bounds(500, 100, 200, 100))),
    ModuleRegistry()
      ..register(text = _Module('test.text', const []), isDefault: true)
      ..register(_Module('test.draw', tools)),
  );

  test('the box type answers, for a box on the page that it may run', () {
    final c = controllerOf(const []);
    var told = 0, changes = 0;
    c
      ..addListener(() => told++)
      ..privateBoxChanges.addListener(() => changes++);
    expect(c.privateEditor('a'), isNull);
    final origin = text.editors['a'] = Object();
    c.privateBoxChanged();
    expect((told, changes), (0, 1), reason: 'it may be told in a build');
    expect(c.privateEditor('a')!.origin, same(origin));
    c.privateEditor('a')!.lock();
    expect((text.locked.join(), c.privateEditor('b')), ('a', null));
    c.disallowedTypes = {'test.text'};
    expect(c.privateEditor('a'), isNull);
    c.disallowedTypes = const {};
    expect(c.privateEditor('a'), isNotNull);
    c.applyExternal(c.page.removeNode('a'), save: false);
    expect(c.privateEditor('a'), isNull);
    text.editors['b'] = Object();
    expect(c.privateEditor('b'), isNotNull);
    c.dispose();
    expect(c.privateEditor('b'), isNull);
    c.privateBoxChanged();
  });

  for (final role in StylusRole.values) {
    testWidgets('a tool of role ${role.name} ${role == StylusRole.eraser ? 'works in' : 'is refused in'} a box with private text', (t) async {
      final tool = _Tool('t', role);
      final c = controllerOf([tool]);
      final tools = CanvasToolSelection()..select(tool);
      addTearDown(tools.dispose);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c, tools: tools))));
      await t.pump();
      text.editors['a'] = Object();
      final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
      Future<void> press(Offset page) async => t.tapAt(
        t.getTopLeft(find.byKey(PageCanvas.overlayKey)) + canvas.view!.toScreen(page),
        kind: PointerDeviceKind.mouse,
      );
      await press(const Offset(150, 150));
      expect(tool.started, role == StylusRole.eraser ? 1 : 0);
      await press(const Offset(550, 150));
      expect(tool.started, role == StylusRole.eraser ? 2 : 1);
      await t.pumpAndSettle();
      expect(find.text(inkInPrivateBoxNotice), role == StylusRole.eraser ? findsNothing : findsOneWidget);
    });
  }
}
