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
import 'support/trouble_world.dart' show FailStore;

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
    // The box is Auto: it draws from the layout, and keeps pos as stored.
    expect(fb.nodes['launch']!.topLeft.dx, isNot(320));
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

  // The Flowchart's layout mode (task 9): what an Auto box, its first drag,
  // Auto-arrange, pins and their undo and redo leave on disk, compared with
  // the data and the geometry computed from it.
  group('layout mode', () {
    final seed = <FlowOp>[
      for (final (i, id) in ['a', 'b', 'c', 'd', 'e'].indexed)
        FlowWireOp.addItem({'id': id, 'title': 'Item $id', if (i > 0 && i < 4) 'group': 'g'}),
      FlowWireOp.addLink({'id': 'l1', 'from': 'a', 'to': 'b', 'kind': 'leads', 'label': 'first'}),
      FlowWireOp.addLink({'id': 'l2', 'from': 'a', 'to': 'c', 'kind': 'leads'}),
      FlowWireOp.addLink({'id': 'l3', 'from': 'b', 'to': 'd', 'kind': 'depends'}),
      FlowWireOp.addLink({'id': 'l4', 'from': 'c', 'to': 'd', 'kind': 'depends'}),
      FlowWireOp.addLink({'id': 'l5', 'from': 'd', 'to': 'e', 'kind': 'leads'}),
    ];

    // The page and its first box in an Auto flow with [seed] items.
    Future<(Notebook, CanvasController, String, String)> started(PageStore s) async {
      final nb = Notebook(s, buildModules(), saveDelay: Duration.zero, bindersFile: File('${root.path}/app/binders.json'));
      await nb.load();
      final c = nb.current!;
      final box = createBox(codec, const Bounds(40, 40, 900, 400));
      c.insertBox(box);
      final base = applyFlowOps(dataOf(c, box.id), [
        FlowRestoreTopOp({...dataOf(c, box.id).top, 'view': 'flow'}),
        FlowWireOp('addGroup', {'id': 'g', 'name': 'Build'}),
      ]) as FlowOpsApplied;
      expect(c.editBox(box.id, base.data, undo: FlowEdit(base.inverse)), isNotNull);
      return (nb, c, nb.currentId!, box.id);
    }

    // The step as the UI makes it: one FlowEdit.
    void edit(CanvasController c, String id, List<FlowOp> ops) {
      final r = applyFlowOps(dataOf(c, id), ops);
      expect(r, isA<FlowOpsApplied>(), reason: r is FlowOpError ? r.message : null);
      final applied = r as FlowOpsApplied;
      expect(c.editBox(id, applied.data, undo: FlowEdit(applied.inverse)), isNotNull);
    }

    Future<FlowData> persisted(PageStore s, String page, String id) async =>
        codec.decode((readPage(await s.readText(page)).node(id)! as BoxRecord).data!.decode(), 1);

    // The saved data equals [live], and the geometry computed from each is the same.
    Future<void> expectSaved(Notebook nb, PageStore s, CanvasController c, String page, String id, {String? why}) async {
      await nb.flush();
      final live = dataOf(c, id), saved = await persisted(s, page, id);
      expect(jsonEncode(codec.encode(saved)), jsonEncode(codec.encode(live)), reason: why);
      final a = layoutFlowchart(live), b = layoutFlowchart(saved);
      expect(b.nodes, a.nodes, reason: why);
      expect([for (final e in b.edges) e.points], [for (final e in a.edges) e.points], reason: why);
      expect([for (final e in b.edges) e.labelRect], [for (final e in a.edges) e.labelRect], reason: why);
      expect(b.bounds, a.bounds, reason: why);
      expect([for (final f in b.frames) f.rect], [for (final f in a.frames) f.rect], reason: why);
    }

    test('Auto, then the first drag, then Manual: saved equals live at each step, and undo and redo agree', () async {
      final nb = (await started(store)).$1;
      final c = nb.current!, page = nb.currentId!;
      final id = c.page.nodes.whereType<BoxRecord>().single.id;
      edit(c, id, seed);
      final auto = dataOf(c, id);
      expect(auto.layoutMode, FlowLayoutMode.auto);
      await expectSaved(nb, store, c, page, id, why: 'auto');
      final drawnAuto = layoutFlowchart(auto);

      // The first drag: one step to Manual, nothing jumps but the dragged item.
      edit(c, id, flowManualOps(auto, drawnAuto, moving: {'c'}, shift: const Offset(40, 24)));
      final manual = dataOf(c, id);
      expect(manual.layoutMode, FlowLayoutMode.manual);
      await expectSaved(nb, store, c, page, id, why: 'manual');
      final drawnManual = layoutFlowchart(manual);
      for (final e in drawnAuto.nodes.entries) {
        expect(drawnManual.nodes[e.key], e.key == 'c' ? e.value.shift(const Offset(40, 24)) : e.value, reason: e.key);
      }

      // Undo is one step back to Auto, redo one step forward.
      c.undo();
      expect(dataOf(c, id).layoutMode, FlowLayoutMode.auto);
      expect(jsonEncode(codec.encode(dataOf(c, id))), jsonEncode(codec.encode(auto)));
      await expectSaved(nb, store, c, page, id, why: 'undo');
      c.redo();
      expect(jsonEncode(codec.encode(dataOf(c, id))), jsonEncode(codec.encode(manual)));
      await expectSaved(nb, store, c, page, id, why: 'redo');
      await nb.flush();
      nb.dispose();

      // A fresh notebook reads the same data and draws the same geometry.
      final again = open();
      await again.load();
      if (again.currentId != page) await again.open(page);
      final loaded = dataOf(again.current!, id);
      expect(jsonEncode(codec.encode(loaded)), jsonEncode(codec.encode(manual)));
      expect(layoutFlowchart(loaded).nodes, drawnManual.nodes);
      await again.flush();
      again.dispose();
    });

    test('pin, then Auto-arrange: the pinned item stays, and undo and redo restore every position', () async {
      final nb = (await started(store)).$1;
      final c = nb.current!, page = nb.currentId!;
      final id = c.page.nodes.whereType<BoxRecord>().single.id;
      edit(c, id, seed);
      final auto = dataOf(c, id);
      edit(c, id, flowManualOps(auto, layoutFlowchart(auto)));
      final placed = dataOf(c, id);
      // Pin one, then scramble another by hand, then Auto-arrange.
      edit(c, id, [
        FlowWireOp.updateItem('b', {'pin': true}),
        FlowWireOp.updateItem('e', {'pos': [900, 700]}),
      ]);
      final pinned = dataOf(c, id);
      expect(pinned.itemsById['b']!.pinned, isTrue);
      await expectSaved(nb, store, c, page, id, why: 'pinned');
      final ops = flowArrangeOps(pinned);
      expect(ops, isNotEmpty);
      edit(c, id, ops);
      final arranged = dataOf(c, id);
      expect(arranged.layoutMode, FlowLayoutMode.manual, reason: 'Auto-arrange never changes layout');
      expect(arranged.itemsById['b']!.pos, pinned.itemsById['b']!.pos, reason: 'a pinned item does not move');
      expect(arranged.itemsById['b']!.pinned, isTrue);
      expect(arranged.itemsById['e']!.pos, isNot((900, 700)));
      await expectSaved(nb, store, c, page, id, why: 'arranged');

      c.undo();
      expect(jsonEncode(codec.encode(dataOf(c, id))), jsonEncode(codec.encode(pinned)), reason: 'one undo restores every position');
      await expectSaved(nb, store, c, page, id, why: 'undo arrange');
      c.undo();
      expect(jsonEncode(codec.encode(dataOf(c, id))), jsonEncode(codec.encode(placed)));
      c.redo();
      c.redo();
      expect(jsonEncode(codec.encode(dataOf(c, id))), jsonEncode(codec.encode(arranged)));
      await expectSaved(nb, store, c, page, id, why: 'redo all');
      await nb.flush();
      nb.dispose();
    });

    test('a failed save, then the retry: the replay writes what the screen holds, and the geometry matches', () async {
      final failing = FailStore(store.directory);
      final nb = (await started(failing)).$1;
      final c = nb.current!, page = nb.currentId!;
      final id = c.page.nodes.whereType<BoxRecord>().single.id;
      edit(c, id, seed);
      await expectSaved(nb, failing, c, page, id, why: 'saved before');
      final auto = dataOf(c, id);

      failing.failWith = const FileSystemException('disk full');
      edit(c, id, flowManualOps(auto, layoutFlowchart(auto), moving: {'d'}, shift: const Offset(0, 80)));
      await nb.flush();
      final stale = await persisted(failing, page, id);
      expect(stale.layoutMode, FlowLayoutMode.auto, reason: 'the file still holds the older flow');

      failing.failWith = null;
      await nb.retrySave();
      await expectSaved(nb, failing, c, page, id, why: 'after the retry');
      final now = await persisted(failing, page, id);
      expect(now.layoutMode, FlowLayoutMode.manual);
      expect(now.itemsById['d']!.pos, isNotNull);
      await nb.flush();
      nb.dispose();
    });
  });
}
