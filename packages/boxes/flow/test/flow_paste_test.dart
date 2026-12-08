// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';


/// Records notices; the flow module stores nothing.
class _Store implements AttachmentStore {
  final List<String> notices = [];

  @override
  void notify(String message) => notices.add(message);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('the flow module stores nothing');
}

// A flow pasted from the clipboard (a flow file) is a new box nobody's steward
// may change: the owner and the steward levels of the box it was copied from
// are not in it, and its content is.
void main() {
  const codec = FlowCodec();

  tearDown(() => FileClipboard.read = () async => const []);

  testWidgets(
    'a pasted steward-owned flow keeps its content and loses its owner and levels',
    (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final owned = (stewardNewFlowData([
        {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
      ], code: 'CODE1') as FlowOpsApplied).data;
      final source = owned.withTop({
        flowSettingsKey: boxSettingsWithStewardLevel(
          owned.top[flowSettingsKey],
          'CODE2',
          StewardLevel.organize,
        ),
      });
      expect(BoxSettings.read(source.top[flowSettingsKey])!.ownerCode, 'CODE1');
      // A flow file as an older build wrote it: the settings are in it.
      final bytes = Uint8List.fromList(
        utf8.encode(
          jsonEncode({'format': 'noted-flow', 'v': 1, 'data': source.toJson()}),
        ),
      );
      FileClipboard.read = () async => [
        IncomingFile('Plan.noted-flow.json', bytes),
      ];

      final module = FlowModule(
        clock: FixedFlowClock(DateTime(2026, 12, 6, 12)),
        weekStart: DateTime.monday,
      );
      final c = CanvasController(
        NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)),
        ModuleRegistry()..register(module),
      );
      addTearDown(c.dispose);
      final store = _Store();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageCanvas(controller: c, attachments: store),
          ),
        ),
      );
      await t.pump();
      await t.runAsync(
        () => t
            .state<PageCanvasState>(find.byType(PageCanvas))
            .pasteFilesAt(const Offset(100, 100)),
      );
      await t.pump();

      final box = c.page.nodes.whereType<BoxRecord>().single;
      expect(box.typeId, flowTypeId);
      final pasted = codec.decode(box.data!.decode(), box.dataVersion);
      expect(pasted.items.map((i) => i.id), ['p1']);
      expect(pasted.items.single.title, 'Core');
      final s = BoxSettings.read(pasted.top[flowSettingsKey]);
      expect(s?.ownerCode, isNull);
      expect(s?.stewardAccess, isEmpty);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE1'), StewardLevel.read);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE2'), StewardLevel.read);
      expect(box.data!.text, isNot(contains('CODE')));
      expect(store.notices, isEmpty);
    },
  );
}
