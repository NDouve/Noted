// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// One eraser drag that empties drawings, in the real notebook: undone after a
// save, on two pages, and beside a change made on another device.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

class _Ctx implements ToolContext {
  _Ctx(this.controller);
  @override
  final CanvasController controller;
  @override
  double get scale => 1;
  @override
  Brightness get brightness => Brightness.light;
  @override
  NotedColors get colors => NotedColors.light;
  @override
  void repaintOverlay() {}
}

void main() {
  const codec = DrawingCodec();
  late Directory dir;
  late List<Notebook> opened;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_eraser_undo');
    opened = [];
  });
  tearDown(() async {
    for (final nb in opened) {
      nb.dispose();
    }
    await deleteTestFolder(dir);
  });

  Future<Notebook> start() async {
    final nb = Notebook(
      PageStore(Directory('${dir.path}/pages')..createSync()),
      buildModules(),
      saveDelay: const Duration(hours: 1), // saves happen on flush()
      recoveryDirectory: Directory('${dir.path}/rec'),
      bindersFile: File('${dir.path}/app/binders.json'),
      templatesDirectory: Directory('${dir.path}/app/templates'),
      cacheDirectory: Directory('${dir.path}/cache'),
    );
    opened.add(nb);
    await nb.load();
    return nb;
  }

  Stroke line(String id, double y) => Stroke(id: id, points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]));

  /// Two drawings below each other, saved: the drag empties both.
  Future<List<String>> draw(Notebook nb) async {
    final ids = <String>[];
    for (var i = 0; i < 2; i++) {
      final box = createBox(codec, Bounds(100, 100 + i * 200, 200, 100));
      nb.current!.insertBox(commitBox(box, codec, DrawingData(strokes: [line('s$i', 50)])));
      ids.add(box.id);
    }
    await nb.flush();
    return ids;
  }

  Future<void>? finish;

  /// [during] runs after the last erased stroke, before the pen lifts; [finish]
  /// then ends the drag.
  void erase(Notebook nb, {Future<void> Function()? during}) {
    final c = nb.current!;
    final eraser = nb.modules.enabled.expand((m) => m.tools).singleWhere((t) => t.stylusRole == StylusRole.eraser);
    ToolPointer at(double y) => ToolPointer(position: Offset(200, y), kind: PointerDeviceKind.mouse, time: Duration.zero);
    c.beginToolMark();
    final s = eraser.start(_Ctx(c), at(110))!;
    c.beginToolSession();
    s.update(at(390));
    void end() {
      s.end();
      c.endToolSession();
    }

    during == null ? end() : finish = during().then((_) => end());
  }

  Map<String, List<String>> ink(NotedPage page) => {
    for (final b in page.nodes.whereType<BoxRecord>())
      if (b.typeId == codec.typeId) b.id: [for (final s in codec.decode(b.data!.decode(), 1).strokes) s.id],
  };

  File file(String id) => File('${dir.path}/pages/$id.canvas');

  test('a save between the drag and Undo, and a restart after it', () async {
    final nb = await start();
    final page = nb.currentId!;
    final ids = await draw(nb);
    final before = readPage(file(page).readAsStringSync());
    erase(nb);
    await nb.flush();
    expect(ink(readPage(file(page).readAsStringSync())), isEmpty);
    nb.current!.undo();
    await nb.flush();
    final after = readPage(file(page).readAsStringSync());
    expect([for (final n in after.nodes) n.toRaw()], [for (final n in before.nodes) n.toRaw()]);
    nb.current!.redo();
    await nb.flush();
    expect(ink(readPage(file(page).readAsStringSync())), isEmpty);
    nb.current!.undo();
    await nb.flush();
    final again = await start();
    await again.open(page);
    expect(ink(again.current!.page), {ids[0]: ['s0'], ids[1]: ['s1']});
  });

  test('another device puts one of the drawings back with its own stroke: Undo says so, then brings back the other', () async {
    final nb = await start();
    final notices = <String>[];
    nb.attachmentNotices.listen(notices.add);
    final page = nb.currentId!;
    final ids = await draw(nb);
    final box = nb.current!.page.node(ids[1])! as BoxRecord;
    erase(nb);
    await nb.flush();
    final now = readPage(file(page).readAsStringSync());
    final theirs = commitBox(box, codec, DrawingData(strokes: [line('theirs', 70)]));
    file(page).writeAsBytesSync(utf8.encode(writePage(now.insertNode(theirs))));
    await nb.checkFile(file(page).path);
    nb.current!.undo();
    await pumpEventQueue();
    expect(notices, ['Not undone: this was changed elsewhere since.']);
    expect(ink(nb.current!.page), {ids[1]: ['theirs']});
    nb.current!.undo();
    await nb.flush();
    expect(ink(readPage(file(page).readAsStringSync())), {ids[0]: ['s0'], ids[1]: ['theirs']});
  });

  for (final what in ['moves', 'draws in']) {
    test('another device $what a drawing during the drag that empties it: Undo gives the ink back, across saves and a restart', () async {
      final nb = await start();
      final page = nb.currentId!;
      final ids = await draw(nb);
      NotedPage saved() => readPage(file(page).readAsStringSync());
      final box = nb.current!.page.node(ids[1])! as BoxRecord;
      final theirs = what == 'moves'
          ? box.withBounds(const Bounds(300, 320, 200, 100))
          : commitBox(box, codec, DrawingData(strokes: [line('s1', 50), line('theirs', 95)]));
      erase(nb, during: () async {
        file(page).writeAsBytesSync(utf8.encode(writePage(saved().replaceNode(theirs))));
        await nb.checkFile(file(page).path);
      });
      await finish!;
      void whole(NotedPage p) {
        expect(ink(p)[ids[0]], ['s0']);
        expect(ink(p)[ids[1]], unorderedEquals(['s1', if (what != 'moves') 'theirs']));
        expect(p.node(ids[1])!.bounds, theirs.bounds);
      }

      for (var again = 0; again < 2; again++) {
        await nb.flush();
        expect(ink(saved())[ids[1]], [if (what != 'moves') 'theirs']);
        nb.current!.undo();
        await nb.flush();
        whole(saved());
        nb.current!.redo();
      }
      nb.current!.undo();
      await nb.flush();
      final fresh = await start();
      await fresh.open(page);
      whole(fresh.current!.page);
    });
  }

  test('two pages: Undo on the second leaves the first as it was saved', () async {
    final nb = await start();
    final first = nb.currentId!;
    await draw(nb);
    erase(nb);
    final second = await nb.createPage();
    final ids = await draw(nb);
    erase(nb);
    nb.current!.undo();
    expect(ink(nb.current!.page), {ids[0]: ['s0'], ids[1]: ['s1']});
    await nb.flush();
    expect(ink(readPage(file(first).readAsStringSync())), isEmpty);
    expect(ink(readPage(file(second).readAsStringSync())), hasLength(2));
  });
}
