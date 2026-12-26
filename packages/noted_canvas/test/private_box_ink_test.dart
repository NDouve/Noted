// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// Ink that starts in the box with private text the user is working in is
/// refused, whichever tool makes it (0024).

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

extension on CanvasController {
  // The opened boxes, or null when there is none.
  String? get openedPrivateBox => openedPrivateBoxes.isEmpty ? null : openedPrivateBoxes.join(' ');
}

void main() {
  CanvasController controllerOf(List<CanvasTool> tools) => CanvasController(
    NotedPage.create(
      PageMeta.create(id: 'p', title: '', order: 0),
    ).insertNode(_box('a', const Bounds(100, 100, 200, 100))).insertNode(_box('b', const Bounds(500, 100, 200, 100))),
    ModuleRegistry()
      ..register(_Module('test.text', const []), isDefault: true)
      ..register(_Module('test.draw', tools)),
  );

  test('a box is opened by a click or the caret, until a lock or a click outside it', () {
    final c = controllerOf(const []);
    addTearDown(c.dispose);
    var told = 0;
    c
      ..addListener(() => told++)
      ..openPrivateBox('a');
    expect(c.openedPrivateBox, isNull);
    c.setPrivateBox('a', isPrivate: true);
    expect(c.openedPrivateBox, isNull, reason: 'not clicked since');
    c.openPrivateBox('a');
    c.leavePrivateBoxes(except: {'a'});
    expect(c.openedPrivateBox, 'a');
    c.leavePrivateBoxes(except: {});
    expect((c.openedPrivateBox, told), (null, 0));
    c.setEditing('a', true);
    c.leavePrivateBoxes(except: {});
    expect(c.openedPrivateBox, 'a', reason: 'the caret is still in it');
    c.setEditing('a', false);
    expect(c.openedPrivateBox, 'a', reason: 'no click has left it');
    c.setEditing('b', true);
    expect(c.openedPrivateBox, 'a', reason: 'the caret in another box is no click');
    c
      ..setPrivateBox('b', isPrivate: true)
      ..openPrivateBox('b');
    expect(c.openedPrivateBoxes, {'a', 'b'});
    c.setPrivateBox('a', isPrivate: false);
    expect(c.openedPrivateBox, 'b');
    c.setPrivateBox('a', isPrivate: true);
    expect(c.openedPrivateBoxes, {'a', 'b'}, reason: 'it came back without a lock');
    c
      ..privateBoxLocked('a')
      ..setPrivateBox('a', isPrivate: false)
      ..setPrivateBox('a', isPrivate: true);
    expect(c.openedPrivateBox, 'b');
  });

  for (final role in StylusRole.values) {
    testWidgets('a tool of role ${role.name} ${role == StylusRole.eraser ? 'works in' : 'is refused in'} the opened box', (t) async {
      final tool = _Tool('t', role);
      final c = controllerOf([tool]);
      final tools = CanvasToolSelection()..select(tool);
      addTearDown(tools.dispose);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c, tools: tools))));
      await t.pump();
      c
        ..setPrivateBox('a', isPrivate: true)
        ..openPrivateBox('a');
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
