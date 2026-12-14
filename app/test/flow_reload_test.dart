// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Reload equivalence for the flow box: a flow built through the same ops the
// UI sends (items, lanes, links, statuses, a moved flowchart item), saved,
// then read back by a fresh notebook from disk and by the MCP server from
// the saved file. The data, the snapshot, the timeline layout and the AI
// text must all be equal.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart' show CanvasController;
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';

void main() {
  const codec = FlowCodec();
  late Directory root;
  late PageStore store;

  Notebook open() => Notebook(
    store,
    buildModules(),
    saveDelay: Duration.zero,
    bindersFile: File('${root.path}/app/binders.json'),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_flow_reload');
    store = PageStore(await Directory('${root.path}/pages').create());
  });

  tearDown(() => deleteTestFolder(root));

  FlowData dataOf(CanvasController c, String id) =>
      codec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  test('a flow built through UI ops reloads equal: data, snapshot, layout and AI text', () async {
    final first = open();
    await first.load();
    final pageId = first.currentId!;
    await first.setAiAccess(pageId, AiAccess.open);
    final c = first.current!;
    final box = createBox(codec, const Bounds(40, 40, 900, 400));
    c.insertBox(box);

    void edit(List<FlowOp> ops) {
      final r = applyFlowOps(dataOf(c, box.id), ops);
      expect(r, isA<FlowOpsApplied>(), reason: r is FlowOpError ? r.message : null);
      final applied = r as FlowOpsApplied;
      expect(c.editBox(box.id, applied.data, undo: FlowEdit(applied.inverse)), isNotNull);
    }

    edit([
      FlowWireOp('addGroup', {'id': 'build', 'name': 'Build'}),
      FlowWireOp('addGroup', {'id': 'ship', 'name': 'Ship'}),
      FlowWireOp('addStatus', {'id': 'review', 'label': 'In review', 'after': 'doing', 'color': '#ff7b1fa2'}),
    ]);
    edit([
      FlowWireOp.addItem({'id': 'design', 'title': 'Design', 'group': 'build', 'start': '2026-12-01', 'end': '2026-12-05', 'owner': 'Sam'}),
      FlowWireOp.addItem({'id': 'code', 'title': 'Code', 'group': 'build', 'start': '2026-12-03', 'end': '2026-12-12', 'progress': 40}),
      FlowWireOp.addItem({'id': 'tests', 'title': 'Tests', 'parent': 'code', 'start': '2026-12-10', 'notes': 'Unit\nand widget'}),
      FlowWireOp.addItem({'id': 'launch', 'title': 'Launch', 'group': 'ship', 'end': '2026-12-20'}),
    ]);
    edit([
      FlowWireOp.addLink({'id': 'l1', 'from': 'design', 'to': 'code', 'kind': 'depends'}),
      FlowWireOp.addLink({'id': 'l2', 'from': 'code', 'to': 'launch', 'kind': 'leads', 'label': 'then'}),
      FlowWireOp.setStatus(['design'], 'done'),
      FlowWireOp.setStatus(['code'], 'review'),
    ]);
    // A flowchart drag: the item gets a position.
    edit([FlowWireOp.updateItem('launch', {'pos': [320, 80]})]);
    final built = dataOf(c, box.id);
    final builtRecord = c.page.node(box.id)! as BoxRecord;
    await first.flush();
    first.dispose();

    final second = open();
    await second.load();
    if (second.currentId != pageId) await second.open(pageId);
    final loadedRecord = second.current!.page.node(box.id)! as BoxRecord;
    final loaded = dataOf(second.current!, box.id);

    // The decoded data and the snapshot.
    expect(jsonEncode(codec.encode(loaded)), jsonEncode(codec.encode(built)));
    expect(loadedRecord.data!.text, builtRecord.data!.text);
    expect(loadedRecord.snapshotText, builtRecord.snapshotText);
    expect(codec.snapshotText(loaded), builtRecord.snapshotText);
    expect(loaded.itemsById['launch']!.pos, (320, 80));

    // Each view's computed layout.
    final fa = layoutFlowchart(built), fb = layoutFlowchart(loaded);
    expect(fb.nodes, fa.nodes);
    expect(fb.bounds, fa.bounds);
    expect([for (final e in fb.edges) e.points], [for (final e in fa.edges) e.points]);
    expect(fb.nodes['launch']!.topLeft.dx, 320);
    final today = parseFlowDate('2026-12-06')!;
    for (final zoom in FlowZoom.values) {
      final a = layoutTimeline(built, zoom: zoom, today: today);
      final b = layoutTimeline(loaded, zoom: zoom, today: today);
      expect(b.rows, a.rows, reason: zoom.value);
      expect(b.bars, a.bars, reason: zoom.value);
      expect(b.milestones, a.milestones, reason: zoom.value);
      expect(b.firstDay, a.firstDay);
      expect(b.lastDay, a.lastDay);
    }

    // The MCP server's read_box text from the saved file is the app's AI text.
    final appText = (codec.aiExposure(loaded) as AiText).text;
    final tools = NotedTools(await NotedLibrary.load(root));
    final read = tools.readBox(box.id, pageId: pageId);
    expect(read.isError, isFalse, reason: read.text);
    expect(read.text, '**flow** · box `${box.id}` · revision: ${boxContentRevision(loadedRecord.data!.decode())}\n\n$appText');

    await second.flush();
    second.dispose();
  });
}
