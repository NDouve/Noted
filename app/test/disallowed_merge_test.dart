// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-11-14-02, task 3. A box whose type is disallowed on its page (by its
// header, a parent, the binder, or any version a merge reads) is merged as a
// switched-off module's box: never decoded, kept as this device has it, the
// other version recorded in its conflicts (0111).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/spy_ai_module.dart';
import 'support/spy_modules.dart';
import 'support/page_save.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

void main() {
  late Directory root;
  late Directory dir;
  late Directory binderDir;
  late Notebook nb;
  late PageStore other;
  late ModuleRegistry modules;
  final sep = Platform.pathSeparator;

  Future<void> start({ModuleRegistry? use}) async {
    root = await Directory.systemTemp.createTemp('noted_disallowed_merge');
    dir = await Directory('${root.path}${sep}pages').create();
    binderDir = await Directory('${root.path}${sep}Work').create();
    modules = use ?? spyModules();
    nb = Notebook(
      PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}${sep}binders.json'),
    );
    other = PageStore(dir);
    await nb.load();
    await other.scan();
    SpyCalls.reset();
  }

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  String pathIn(Directory d, String id) => '${d.path}$sep$id.canvas';
  NotedPage readFile(String path) => readPage(File(path).readAsStringSync());
  List<int> bytes(NotedPage p) => utf8.encode(writePage(p));
  Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 20));

  const boxId = 'd000000000000001';
  final s0 = spyStroke('s0', 30, t0: 1);
  final s1 = spyStroke('s1', 60, t0: 2);
  final s2 = spyStroke('s2', 90, t0: 3);

  BoxRecord boxOf(NotedPage p) => p.node(boxId)! as BoxRecord;

  /// The box is conflicted, holds mine's data, version, snapshot and revision
  /// as they were, and records [theirs] verbatim.
  void expectKeptMine(NotedPage page, BoxRecord mine, BoxRecord theirs, {String? why}) {
    final b = boxOf(page);
    expect(b.isConflicted, isTrue, reason: '$why: the box is conflicted');
    expect(b.data!.text, mine.data!.text, reason: '$why: data is mine');
    expect(b.dataVersion, mine.dataVersion, reason: '$why: v');
    expect(b.snapshotText, mine.snapshotText, reason: '$why: snapshot');
    expect(b.rev, mine.rev, reason: '$why: rev');
    expect(b.conflicts.single.node!.text, theirs.toRaw().text, reason: '$why: theirs verbatim');
  }

  // ------------------------------------------------------------------------
  // 0. The regression guard: with a type a module can switch off, strokes added
  // on both sides to a page that allows the type merge through the codec.

  test('0 (guard) with the type allowed, strokes added on both sides merge through the codec', () async {
    await start();
    final id = nb.currentId!;
    final c = nb.current!;
    c.insertBox(spyDrawingBox(boxId, [s0]));
    await nb.flush();
    final base = readFile(pathIn(dir, id));
    c.editBox(boxId, DrawingData(strokes: [s0, s1]));
    final theirs = base.replaceNode(withStrokes(boxOf(base), [s0, s2]));
    await busyRetry(() => other.save(theirs));
    SpyCalls.reset();
    await nb.checkFile(pathIn(dir, id));
    await pump();
    final merged = nb.current!.page;
    expect(boxOf(merged).isConflicted, isFalse);
    final ids = [for (final s in const DrawingCodec().decode(boxOf(merged).data!.decode(), 1).strokes) s.id];
    expect(ids, unorderedEquals(['s0', 's1', 's2']));
    expect(SpyCalls.of(spyDrawing, 'merge'), greaterThan(0), reason: 'the spy sees the merge');
  });

  // ------------------------------------------------------------------------
  // 1. The open page, the type disallowed by the page, a parent or the binder.

  for (final by in ['the page header', 'a parent page', 'the binder']) {
    test('1 the open page: a box of a type disallowed by $by is conflicted, never decoded', () async {
      await start();
      late String id;
      late Directory home;
      late Future<void> Function() disallow;
      switch (by) {
        case 'the page header':
          id = nb.currentId!;
          home = dir;
          disallow = () => nb.setBoxType(id, spyDrawing, false);
        case 'a parent page':
          final parent = await nb.createPage();
          id = await nb.createPage(parentId: parent);
          home = dir;
          disallow = () => nb.setBoxType(parent, spyDrawing, false);
        default:
          final section = await nb.addBinder(binderDir.path);
          id = await nb.createPage(binderPath: section.path);
          home = binderDir;
          disallow = () => nb.setBinderBoxType(section.path, spyDrawing, false);
      }
      expect(nb.currentId, id);
      final c = nb.current!;
      c.insertBox(spyDrawingBox(boxId, [s0]));
      await nb.flush();
      final path = pathIn(home, id);
      final base = readFile(path);
      // An unsaved stroke, then the disallow, then an external write.
      c.editBox(boxId, DrawingData(strokes: [s0, s1]));
      final mine = boxOf(c.page);
      await disallow();
      final until = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
      while (nb.boxTypeAvailabilityFor(id, spyDrawing).allowed && DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(nb.boxTypeAvailabilityFor(id, spyDrawing).allowed, isFalse, reason: 'the disallow took effect');
      expect(c.disallowedTypes, contains(spyDrawing), reason: 'the controller was told');
      final theirsBox = withStrokes(boxOf(base), [s0, s2]);
      await busyRetry(() => PageStore(home).save(base.replaceNode(theirsBox)));
      SpyCalls.reset();
      await nb.checkFile(path);
      await pump();
      expectKeptMine(nb.current!.page, mine, theirsBox, why: by);
      expect(SpyCalls.total(spyDrawing), 0);
    });
  }

  // ------------------------------------------------------------------------
  // 2. The allow-list changed on one side: memory allows the type, the other
  // version's header disallows it.

  group('2 the other version disallows the type', () {
    late String id;
    late NotedPage base;
    late NotedPage theirsPage;
    late BoxRecord theirsBox;

    NotedPage withDisallow(NotedPage p) => p.withMeta(p.meta.withBoxType(spyDrawing, false));

    void expectMergedHeader(NotedPage p) {
      expect(p.meta.boxTypeChoice(spyDrawing), isFalse, reason: 'the merged header disallows the type');
    }

    Future<void> prepare({required bool open}) async {
      await start();
      id = nb.currentId!;
      nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
      await nb.flush();
      base = readFile(pathIn(dir, id));
      theirsBox = withStrokes(boxOf(base), [s0, s2]);
      theirsPage = withDisallow(base.replaceNode(theirsBox));
      if (!open) {
        await nb.createPage(); // id is closed now
        await nb.checkFile(pathIn(dir, id));
        await pump();
      }
    }

    test('through the watcher, on the open page', () async {
      await prepare(open: true);
      nb.current!.editBox(boxId, DrawingData(strokes: [s0, s1]));
      final mine = boxOf(nb.current!.page);
      await busyRetry(() => other.save(theirsPage));
      SpyCalls.reset();
      await nb.checkFile(pathIn(dir, id));
      await pump();
      expectKeptMine(nb.current!.page, mine, theirsBox);
      expectMergedHeader(nb.current!.page);
      expect(SpyCalls.total(spyDrawing), 0);
      await nb.flush();
      expectMergedHeader(readFile(pathIn(dir, id)));
    });

    test('through mergeRemote, on the open page (guard: a notify syncs the set too)', () async {
      await prepare(open: true);
      nb.current!.editBox(boxId, DrawingData(strokes: [s0, s1]));
      final mine = boxOf(nb.current!.page);
      // Saved first, with the type still allowed: that save may read the box.
      await nb.flush();
      SpyCalls.reset();
      final r = await nb.mergeRemote(pathIn(dir, id), bytes(base), bytes(theirsPage));
      expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
      expectKeptMine(nb.current!.page, mine, theirsBox);
      expect(nb.current!.disallowedTypes, contains(spyDrawing), reason: 'the controller holds the merged header set');
      expectMergedHeader(nb.current!.page);
      expect(SpyCalls.total(spyDrawing), 0);
    });

    test('through mergeRemote, on a closed page', () async {
      await prepare(open: false);
      final mineBox = withStrokes(boxOf(base), [s0, s1]);
      await busyRetry(() => other.save(base.replaceNode(mineBox)));
      SpyCalls.reset();
      final r = await nb.mergeRemote(pathIn(dir, id), bytes(base), bytes(theirsPage));
      expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
      final saved = readFile(pathIn(dir, id));
      expectKeptMine(saved, mineBox, theirsBox);
      expectMergedHeader(saved);
      expect(SpyCalls.total(spyDrawing), 0);
    });
  });

  // ------------------------------------------------------------------------
  // 3. With an undo step on the page, the history compares the page before and
  // after an outside change, and asks a box type with settings whether only
  // those differ. The change that disallows the type is compared under its own
  // restrictions (R-4 of the 2026-12-23 invariants review).

  for (final by in ['the watcher', 'mergeRemote']) {
    for (final disallow in [true, false]) {
      test('3 an undo step, and by $by a new version of an AI box${disallow ? ', disallowed with it: never decoded' : ' (guard: compared when allowed)'}', () async {
        final spy = SpyAiCodec();
        await start(
          use: ModuleRegistry()
            ..register(const NoteModule(), alwaysOn: true, isDefault: true)
            ..register(SpyAiModule(spy)),
        );
        final id = nb.currentId!;
        final c = nb.current!;
        const codec = AiCodec();
        c.insertBox(createBox(codec, const Bounds(20, 20, 300, 200)).withId(boxId));
        await nb.flush();
        final base = readFile(pathIn(dir, id));
        final next = commitBox(boxOf(base), codec, codec.decode({...codec.encode(codec.create())! as Map<String, Object?>, 'x': 1}, 1));
        var theirs = base.replaceNode(next);
        if (disallow) theirs = theirs.withMeta(theirs.meta.withBoxType(aiBoxTypeId, false));
        spy.decodes = 0;
        if (by == 'mergeRemote') {
          final r = await nb.mergeRemote(pathIn(dir, id), bytes(base), bytes(theirs));
          expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
        } else {
          await busyRetry(() => other.save(theirs));
          await nb.checkFile(pathIn(dir, id));
        }
        await pump();
        expect(boxOf(c.page).rev, next.rev, reason: 'taken in');
        expect(c.disallowedTypes, disallow ? {aiBoxTypeId} : isEmpty, reason: 'the exact set after it');
        expect(spy.decodes, disallow ? 0 : greaterThan(0));
      });
    }
  }

  test('3 an outside change that fails on the open page leaves the exact set in force, not the union with its header', () async {
    final spy = SpyAiCodec();
    await start(
      use: ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(DrawingModule())
        ..register(SpyAiModule(spy)),
    );
    final id = nb.currentId!;
    final c = nb.current!;
    const codec = AiCodec();
    c.insertBox(createBox(codec, const Bounds(20, 20, 300, 200)).withId(boxId));
    await nb.flush();
    final base = readFile(pathIn(dir, id));
    final next = commitBox(boxOf(base), codec, codec.decode({...codec.encode(codec.create())! as Map<String, Object?>, 'x': 1}, 1));
    final page = base.replaceNode(next);
    final theirs = page.withMeta(page.meta.withBoxType(DrawingCodec.id, false));
    spy.failSettings = true;
    final r = await nb.mergeRemote(pathIn(dir, id), bytes(base), bytes(theirs));
    expect(r.outcome, RemoteMergeOutcome.refused, reason: '$r');
    expect(boxOf(c.page).rev, boxOf(base).rev, reason: 'nothing was taken in');
    expect(c.disallowedTypes, isEmpty, reason: 'the page allows the drawing still');
    spy.failSettings = false;
  });

  // ------------------------------------------------------------------------
  // 6. Conflict copies never merge content through a codec (guard, against a
  // future codec merge).

  for (final open in [true, false]) {
    test('6 (guard) a conflict copy merged into the ${open ? 'open' : 'closed'} page merges nothing through a codec', () async {
      await start();
      final id = nb.currentId!;
      nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
      await nb.flush();
      final original = readFile(pathIn(dir, id));
      if (!open) {
        await nb.createPage();
        await nb.checkFile(pathIn(dir, id));
        await pump();
      } else {
        nb.current!.editBox(boxId, DrawingData(strokes: [s0, s1]));
        await nb.flush();
      }
      final copy = original.replaceNode(withStrokes(boxOf(original), [s0, s2]));
      final copyPath = '${dir.path}$sep$id-DESKTOP-9.canvas';
      File(copyPath).writeAsStringSync(writePage(copy));
      SpyCalls.reset();
      await nb.checkFile(copyPath);
      await pump();
      // Not no decode: the page allows the type, and its write looks for files
      // that only the replaced version embeds.
      expect(SpyCalls.of(spyDrawing, 'merge'), 0);
    });
  }

  // ------------------------------------------------------------------------
  // 7. Whether a kept entry may go is asked without decoding a type that its own
  // page, or another entry's that is still to land, disallows (0166).

  for (final own in [true, false]) {
    test('7 a kept entry is judged with no codec call when ${own ? 'its own page' : 'a waiting entry'} disallows the type', () async {
      await start();
      nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
      await nb.flush();
      final now = readFile(pathIn(dir, nb.currentId!));
      final was = now.replaceNode(withStrokes(boxOf(now), [s1]));
      String off(NotedPage p) => writePage(p.withMeta(p.meta.withBoxType(spyDrawing, false)));
      final entry = (folder: dir.path, pageId: now.id, page: off(was), base: null, binder: null);
      // A kept copy is read by the page's header, not its own.
      final copy = (folder: dir.path, pageId: now.id, page: off(was), base: off(was), binder: null);
      final waiting = (folder: dir.path, pageId: now.id, page: off(now.replaceNode(withStrokes(boxOf(now), [s2]))), base: null, binder: null);
      // What takes its place: nothing is given back to the page, which may read it.
      final by = (folder: dir.path, pageId: now.id, page: writePage(now), base: null, binder: null);
      SpyCalls.reset();
      await nb.recoveryStoreForTest!.mayGo!(own ? entry : copy, by, () => [if (!own) waiting], FolderLooks(const Duration(seconds: 5), () => Duration.zero, Timer.new));
      await pump();
      expect(SpyCalls.total(spyDrawing), 0);
    });
  }

  for (final (what, pageOff, baseOff) in [('both its pages disallow', true, true), ('only its base disallows', false, true)]) {
    test('7 the versions of a landed entry are judged with no codec call when $what the type', () async {
      await start();
      final id = nb.currentId!;
      nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
      await nb.flush();
      await nb.open(await nb.createPage()); // [id] is closed now
      final now = readFile(pathIn(dir, id));
      NotedPage as(NotedPage p, bool off) => off ? p.withMeta(p.meta.withBoxType(spyDrawing, false)) : p;
      final store = nb.recoveryStoreForTest!;
      await store.write(
        folder: dir.path,
        page: as(now.replaceNode(withStrokes(boxOf(now), [s1])), pageOff),
        baseText: writePage(as(now.replaceNode(withStrokes(boxOf(now), [s2])), baseOff)),
        time: DateTime.utc(2026),
      );
      // Counted when the first copy is written: that one is read by the page's
      // header later.
      int? decodes;
      store.hook = (p) async {
        if (p == 'write') decodes ??= SpyCalls.total(spyDrawing);
      };
      SpyCalls.reset();
      await nb.recoverNowForTest();
      await pump();
      expect(decodes, 0);
    });
  }

  // ------------------------------------------------------------------------
  // 14. The notebook is the one pusher of the controller's set: with no canvas
  // mounted, it is current before the notebook's own listeners run.

  group('14 the controller holds the set before the notebook notifies', () {
    late CanvasController c;
    late String id;
    final atNotebook = <bool>[];
    var controllerNotified = 0;

    Future<void> watchOpenPage() async {
      c = nb.current!;
      id = nb.currentId!;
      atNotebook.clear();
      controllerNotified = 0;
      c.addListener(() => controllerNotified++);
      nb.addListener(() => atNotebook.add(c.disallowedTypes.contains(spyDrawing)));
      expect(c.disallowedTypes, isEmpty);
    }

    void expectPushed(String source, {bool has = true}) {
      expect(controllerNotified, greaterThan(0), reason: '$source: the controller notified');
      expect(c.disallowedTypes.contains(spyDrawing), has, reason: '$source: the set');
      expect(atNotebook, isNotEmpty, reason: '$source: the notebook notified');
      expect(atNotebook.last, has, reason: '$source: current when the notebook\'s listeners ran');
      // The first notebook notify after the change already saw it.
      expect(atNotebook.contains(has), isTrue, reason: source);
    }

    test('the page header', () async {
      await start();
      await watchOpenPage();
      await nb.setBoxType(id, spyDrawing, false);
      expectPushed('page header');
      await nb.setBoxType(id, spyDrawing, null);
      expect(c.disallowedTypes, isEmpty, reason: 'allowed again');
    });

    test('a parent page header', () async {
      await start();
      final parent = await nb.createPage();
      await nb.createPage(parentId: parent);
      await watchOpenPage();
      await nb.setBoxType(parent, spyDrawing, false);
      expectPushed('parent header');
    });

    test('the binder (a change made through the notebook)', () async {
      await start();
      final section = await nb.addBinder(binderDir.path);
      await nb.createPage(binderPath: section.path);
      await watchOpenPage();
      await nb.setBinderBoxType(section.path, spyDrawing, false);
      await _until(() => c.disallowedTypes.contains(spyDrawing), 'the binder write');
      expectPushed('binder');
    });

    test('the binder file, changed by another device', () async {
      await start();
      final section = await nb.addBinder(binderDir.path);
      await nb.createPage(binderPath: section.path);
      await watchOpenPage();
      final file = File('${binderDir.path}${Platform.pathSeparator}$binderFileName');
      file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withBoxType(spyDrawing, false).write());
      await nb.checkBinderFile(file.path);
      await _until(() => c.disallowedTypes.contains(spyDrawing), 'the binder file was read');
      expectPushed('binder file');
    });

    test('a move to another binder', () async {
      await start();
      final section = await nb.addBinder(binderDir.path);
      await nb.setBinderBoxType(section.path, spyDrawing, false);
      await _until(() => nb.binderBoxType(section.path, spyDrawing) == false, 'the binder write');
      await watchOpenPage();
      expect(c.disallowedTypes, isEmpty, reason: 'the page is in no binder');
      expect(await nb.moveToLocation(id, binderPath: section.path), isTrue);
      // The page is installed again: the new controller holds the set.
      expect(nb.current!.disallowedTypes, contains(spyDrawing), reason: 'move');
      expect(nb.currentId, id);
    });

    test('a module switched on again', () async {
      await start();
      await watchOpenPage();
      await nb.setBoxType(id, spyDrawing, false);
      modules.setEnabled(spyDrawing, false);
      await nb.setAiAccess(id, AiAccess.open); // any notify
      expect(c.disallowedTypes, isEmpty, reason: 'a module that is off is not a disallowed type');
      modules.setEnabled(spyDrawing, true);
      atNotebook.clear();
      await nb.setAiAccess(id, AiAccess.guarded);
      expectPushed('module on');
    });
  });
}

Future<void> _until(bool Function() done, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
