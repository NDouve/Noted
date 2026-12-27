// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A draft open in a box when another version of the open page arrives whose
// header disallows the box's type: what was typed goes in the merged page and
// in the file, the other version is recorded where it changed or deleted the
// box, and the box is still never decoded (0166).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/home.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_box_sheet/src/ui/sheet_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/page_save.dart';
import 'support/real_io.dart';
import 'support/spy_ai_module.dart';
import 'support/spy_modules.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied;

const boxId = 'd000000000000001';
const otherId = 'd000000000000002';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sep = Platform.pathSeparator;
  final s0 = spyStroke('s0', 30, t0: 1);
  final s1 = spyStroke('s1', 60, t0: 2);
  final s2 = spyStroke('s2', 90, t0: 3);
  final s3 = spyStroke('s3', 120, t0: 4);

  late Directory root, dir;
  late FailStore store;
  late Notebook nb;

  Future<void> start({ModuleRegistry? use, String? file, NotedPage? page}) async {
    root = await Directory.systemTemp.createTemp('noted_disallowed_draft');
    dir = await Directory('${root.path}${sep}pages').create();
    if (page != null) File('${dir.path}$sep$file').writeAsStringSync(writePage(page));
    store = FailStore(dir);
    nb = Notebook(
      store,
      use ?? spyModules(),
      saveDelay: const Duration(hours: 1),
      bindersFile: File('${root.path}${sep}binders.json'),
      recoveryDirectory: Directory('${root.path}${sep}recovery'),
      backoffFirst: const Duration(hours: 1),
      copyRetireAfter: const Duration(hours: 1),
    );
    await nb.load();
    if (page != null && nb.currentId != page.id) await nb.open(page.id);
  }

  Future<void> stop() async {
    nb.dispose();
    await deleteTestFolder(root);
  }

  String pathOf(String id) => '${dir.path}$sep$id.canvas';
  NotedPage readFile(String id) => readPage(File(pathOf(id)).readAsStringSync());
  List<int> bytes(NotedPage p) => utf8.encode(writePage(p));
  Future<void> writeOther(NotedPage p) => busyRetry(() => PageStore(dir).save(p));
  BoxRecord boxOf(NotedPage p, [String id = boxId]) => p.node(id)! as BoxRecord;
  NotedPage disallowed(NotedPage p, [String type = spyDrawing]) => p.withMeta(p.meta.withBoxType(type, false));
  List<String> strokes(BoxRecord b) => [
    for (final s in const DrawingCodec().decode(b.data!.decode(), 1).strokes) s.id,
  ];

  // What an inline editor does: it holds a draft and registers its commit, which
  // adds [add] to what the box holds then. Returns whether the draft is still open.
  // Decodes are counted from its commit on.
  bool Function() openDraft({String id = boxId, required Stroke add}) {
    final c = nb.current!;
    var open = true;
    late void Function() commit;
    commit = () {
      if (!open) return;
      open = false;
      final now = const DrawingCodec().decode(boxOf(c.page, id).data!.decode(), 1);
      c.editBox(id, DrawingData(strokes: [...now.strokes, add]));
      c.removeEditorCommit(commit);
      SpyCalls.reset();
    };
    c.addEditorCommit(commit, boxId: id);
    return () => open;
  }

  // The screen and the file both hold [drawn] in the box and record [theirs]
  // (null: nothing), and the type is off.
  void expectKept(String id, List<String> drawn, {String? records, bool deleted = false}) {
    final c = nb.current!;
    expect(SpyCalls.total(spyDrawing), 0, reason: 'never decoded or merged by its codec');
    expect(c.disallowedTypes, {spyDrawing});
    for (final (where, page) in [('on screen', c.page), ('in the file', readFile(id))]) {
      expect(page.meta.boxTypeChoice(spyDrawing), isFalse, reason: where);
      final b = boxOf(page);
      expect(strokes(b), drawn, reason: where);
      if (deleted) {
        expect(b.conflicts.single.deleted, isTrue, reason: where);
      } else if (records == null) {
        expect(b.isConflicted, isFalse, reason: where);
      } else {
        expect(b.conflicts.single.node!.text, contains(records), reason: where);
      }
    }
    expect(nb.hasConflict(id), deleted || records != null, reason: 'the page\'s mark');
  }

  for (final by in ['the watcher', 'mergeRemote']) {
    for (final theirsDoes in ['leaves', 'edits', 'deletes']) {
      for (final unsaved in [false, true]) {
        if (unsaved && theirsDoes == 'leaves') continue;
        test('by $by, a version that disallows the type and $theirsDoes the box${unsaved ? ', edited here too' : ''}: the draft is kept', () async {
          await start();
          addTearDown(stop);
          final id = nb.currentId!;
          final c = nb.current!;
          c.insertBox(spyDrawingBox(boxId, [s0]));
          await nb.flush();
          final base = readFile(id);
          if (unsaved) c.editBox(boxId, DrawingData(strokes: [s0, s3]));
          final open = openDraft(add: s1);
          final theirs = disallowed(switch (theirsDoes) {
            'edits' => base.replaceNode(withStrokes(boxOf(base), [s0, s2])),
            'deletes' => base.removeNode(boxId),
            _ => base,
          });
          // No listener is told the page with the draft but not the new header.
          final headers = <bool?>[];
          nb.addListener(() => headers.add(c.page.meta.boxTypeChoice(spyDrawing)));
          if (by == 'mergeRemote') {
            final r = await nb.mergeRemote(pathOf(id), bytes(base), bytes(theirs));
            expect(r.outcome, RemoteMergeOutcome.merged, reason: '$r');
          } else {
            await writeOther(theirs);
            await nb.checkFile(pathOf(id));
            expect(nb.hasConflict(id), theirsDoes != 'leaves', reason: 'the mark is right at once');
          }
          await nb.flush();
          expect(open(), isFalse);
          expect(headers, isNot(contains(null)), reason: 'only the merged page is told');
          expectKept(
            id,
            ['s0', 's1', if (unsaved) 's3'],
            records: theirsDoes == 'edits' ? 's2' : null,
            deleted: theirsDoes == 'deletes',
          );
        });
      }
    }
  }

  test('a draft in a box of another type stays open, and what it writes later is kept', () async {
    await start();
    addTearDown(stop);
    final id = nb.currentId!;
    final c = nb.current!;
    const other = DrawingCodec.id;
    c.insertBox(spyDrawingBox(boxId, [s0]));
    c.insertBox(spyDrawingBox(otherId, [s0], type: other, at: const Bounds(20, 400, 300, 200)));
    await nb.flush();
    final base = readFile(id);
    openDraft(add: s1);
    final stillOpen = openDraft(id: otherId, add: s3);
    await writeOther(disallowed(base));
    await nb.checkFile(pathOf(id));
    await nb.flush();
    expect((stillOpen(), c.hasOpenEditorCommits), (true, true));
    expect(boxOf(c.page, otherId).toRaw(), boxOf(base, otherId).toRaw());
    expectKept(id, ['s0', 's1']);
    c.commitOpenEditors();
    await nb.flush();
    expect(strokes(boxOf(readFile(id), otherId)), ['s0', 's3']);
    expect(strokes(boxOf(readFile(id))), ['s0', 's1']);
  });

  test('a save that then fails keeps the draft in recovery, and it lands later', () async {
    await start();
    addTearDown(stop);
    final id = nb.currentId!;
    nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
    await nb.flush();
    final base = readFile(id);
    openDraft(add: s1);
    await writeOther(disallowed(base.replaceNode(withStrokes(boxOf(base), [s0, s2]))));
    store.failWith = accessDenied();
    await nb.checkFile(pathOf(id));
    await nb.flush();
    expect(strokes(boxOf(readFile(id))), ['s0', 's2']);
    final kept = nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == id);
    expect([for (final e in kept) strokes(boxOf(e.page))], [
      ['s0', 's1'],
    ]);
    store.failWith = null;
    await nb.saveOpenPageForTest();
    expectKept(id, ['s0', 's1'], records: 's2');
  });

  // The header of a conflict copy, or of the original an open copy is merged
  // with, isn't taken in, so the hook gives the merge the header.
  group('a conflict copy', () {
    for (final off in [true, false]) {
      test('merged into the open page, ${off ? 'with a header that disallows the type: the draft is kept' : 'its header not taken in: the draft stays open'}', () async {
        await start();
        addTearDown(stop);
        final id = nb.currentId!;
        final c = nb.current!;
        c.insertBox(spyDrawingBox(boxId, [s0]));
        await nb.flush();
        final base = readFile(id);
        final open = openDraft(add: s1);
        final copy = File('${dir.path}$sep$id-DESKTOP-9.canvas')
          ..writeAsStringSync(writePage(disallowed(base.replaceNode(withStrokes(boxOf(base), [s0, s2])))));
        if (off) nb.conflictMergeHook = disallowed;
        await nb.checkFile(copy.path);
        expect(open(), !off);
        if (!off) {
          expect(c.disallowedTypes, isEmpty);
          c.commitOpenEditors();
        }
        await nb.flush();
        // Retired now or at its next check: it is held either way.
        await nb.checkFile(copy.path);
        expect(copy.existsSync(), isFalse);
        if (off) return expectKept(id, ['s0', 's1'], records: 's2');
        expect(writePage(readFile(id)), allOf(contains('s1'), contains('s2')));
      });
    }

    test('that is the open page\'s own file, merged with the original: the draft is kept in the original', () async {
      const id = 'p1';
      final page = NotedPage.create(PageMeta.create(id: id, title: 'Page', order: 0)).insertNode(spyDrawingBox(boxId, [s0]));
      const own = '$id-NOTED-MCP-0123456789abcdef.canvas';
      await start(file: own, page: page);
      addTearDown(stop);
      final open = openDraft(add: s1);
      File(pathOf(id)).writeAsStringSync(writePage(page.replaceNode(withStrokes(boxOf(page), [s0, s2]))));
      nb.conflictMergeHook = disallowed;
      await nb.checkFile('${dir.path}$sep$own');
      expect(nb.pageFileForTest(id), pathOf(id));
      expect(nb.hasConflict(id), isTrue, reason: 'the mark is right at once');
      await nb.flush();
      expect(open(), isFalse);
      expectKept(id, ['s0', 's1'], records: 's2');
    });
  });

  test('a header that disallows the type, written while the page was being opened: the draft is kept', () async {
    await start();
    addTearDown(stop);
    final id = nb.currentId!;
    nb.current!.insertBox(spyDrawingBox(boxId, [s0]));
    await nb.createPage(); // [id] is closed
    await nb.flush();
    late bool Function() open;
    nb.syncHook = (point, _) async {
      if (point != 'closed-update-read') return;
      nb.syncHook = null;
      await nb.open(id);
      open = openDraft(add: s1);
    };
    await nb.setBoxType(id, spyDrawing, false);
    expect((nb.currentId, open()), (id, false));
    await nb.flush();
    expectKept(id, ['s0', 's1']);
  });

  test('the undo history compares the page with the draft under both headers: never decoded', () async {
    final spy = SpyAiCodec();
    await start(
      use: ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(SpyAiModule(spy)),
    );
    addTearDown(stop);
    final id = nb.currentId!;
    final c = nb.current!;
    const codec = AiCodec();
    AiBoxData data(int x) => codec.decode({...codec.encode(codec.create())! as Map<String, Object?>, 'x': x}, 1);
    c.insertBox(createBox(codec, const Bounds(20, 20, 300, 200)).withId(boxId));
    await nb.flush();
    final base = readFile(id);
    late void Function() commit;
    commit = () {
      c.editBox(boxId, data(1));
      c.removeEditorCommit(commit);
      spy.decodes = 0;
    };
    c.addEditorCommit(commit, boxId: boxId);
    await writeOther(disallowed(base.replaceNode(commitBox(boxOf(base), codec, data(2))), aiBoxTypeId));
    await nb.checkFile(pathOf(id));
    expect(spy.decodes, 0);
    expect(c.disallowedTypes, {aiBoxTypeId});
    expect(boxOf(c.page).data!.decode(), containsPair('x', 1));
    expect(boxOf(c.page).conflicts, hasLength(1));
  });

  test('a change that fails on the open page: the draft is on the page and is saved', () async {
    final spy = SpyAiCodec();
    await start(
      use: ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(SpyModule<DrawingData>(spyDrawing, DrawingModule()))
        ..register(SpyAiModule(spy)),
    );
    addTearDown(stop);
    final id = nb.currentId!;
    final c = nb.current!;
    const codec = AiCodec();
    c.insertBox(spyDrawingBox(boxId, [s0]));
    c.insertBox(createBox(codec, const Bounds(20, 400, 300, 200)).withId(otherId));
    await nb.flush();
    final base = readFile(id);
    final open = openDraft(add: s1);
    final next = commitBox(boxOf(base, otherId), codec, codec.decode({...codec.encode(codec.create())! as Map<String, Object?>, 'x': 1}, 1));
    // The undo history can't compare the AI box.
    spy.failSettings = true;
    final r = await nb.mergeRemote(pathOf(id), bytes(base), bytes(disallowed(base.replaceNode(next))));
    spy.failSettings = false;
    expect(r.outcome, RemoteMergeOutcome.refused, reason: '$r');
    expect(open(), isFalse);
    expect(c.disallowedTypes, isEmpty);
    await nb.flush();
    expect(strokes(boxOf(readFile(id))), ['s0', 's1']);
  });

  test('the draft counts as this app\'s own edit: a copy merged before it is retired, not merged again', () async {
    var now = DateTime.now();
    await start();
    nb.now = () => now;
    addTearDown(stop);
    final id = nb.currentId!;
    final page = await PageStore(dir).load(id);
    await nb.createPage(); // [id] is closed
    final away = nb.currentId!;
    final copy = File('${dir.path}$sep$id-DESKTOP-9.canvas')
      ..writeAsStringSync(writePage(page.insertNode(spyDrawingBox(boxId, [s0]))));
    await nb.checkFile(copy.path);
    expect(copy.existsSync(), isFalse);
    await nb.open(id);
    nb.current!.editBox(boxId, DrawingData(strokes: [s0, s3]));
    await nb.flush();
    openDraft(add: s1);
    await writeOther(disallowed(readFile(id)));
    await nb.checkFile(pathOf(id));
    await nb.flush();
    await nb.open(away);
    now = now.add(const Duration(hours: 2));
    await nb.recoverNowForTest();
    expect(strokes(boxOf(readFile(id))), ['s0', 's1', 's3']);
    expect(boxOf(readFile(id)).conflicts, isEmpty);
    // With its type off, nothing can tell whether the copy's box holds a file that is
    // nowhere else: the copy waits, marked as landed, until the type is on again.
    expect((await nb.recoveryStoreForTest!.list()).entries.single.landed, isNotNull);
    await nb.open(id);
    nb.current!.updateMeta(nb.current!.page.meta.withBoxType(spyDrawing, true));
    await nb.flush();
    await nb.open(away);
    now = now.add(const Duration(hours: 2));
    await nb.recoverNowForTest();
    expect(strokes(boxOf(readFile(id))), ['s0', 's1', 's3']);
    expect((await nb.recoveryStoreForTest!.list()).entries, isEmpty);
  });

  testWidgets('a half-typed Sheet cell is on the page and in the file', (t) async {
    t.view.physicalSize = const Size(1600, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const codec = SheetCodec();
    late AppSettings settings;
    late NotedPage base;
    late String id;
    SheetData filled(SheetData data, int column, String text) =>
        (SheetCommands(data).commitText(CellAddress(0, 0, column), text) as SheetChanged).data;
    SheetData sheetIn(BoxRecord b) => codec.decode(b.data!.decode(), 1);
    await t.runAsync(() async {
      await start(use: buildModules());
      settings = AppSettings(File('${root.path}${sep}settings.json'));
      id = nb.currentId!;
      nb.current!.insertBox(createBox(codec, const Bounds(20, 20, 640, 360)).withId(boxId));
      await nb.flush();
      base = readFile(id);
    });
    await t.pumpWidget(MaterialApp(home: Home(notebook: nb, settings: settings)));
    final sheet = find.byType(SheetBoxView);
    for (var i = 0; i < 100 && sheet.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => realIoPause(10));
    }
    final view = t.state<SheetBoxViewState>(sheet);
    final grid = t.renderObject<RenderBox>(find.byKey(sheetGridKey));
    await t.tapAt(grid.localToGlobal(view.window.rectOf(0, 0, 0, 0).center), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 400));
    await t.sendKeyEvent(LogicalKeyboardKey.f2);
    await t.pump();
    await t.enterText(find.byKey(sheetCellEditorKey), 'half typed');
    expect(nb.current!.hasOpenEditorCommits, isTrue);
    await t.runAsync(() async {
      final theirs = commitBox(boxOf(base), codec, filled(sheetIn(boxOf(base)), 1, 'from there'));
      await writeOther(disallowed(base.replaceNode(theirs), codec.typeId));
      await nb.checkFile(pathOf(id));
      await nb.flush();
    });
    await t.pump();
    expect(nb.current!.disallowedTypes, {codec.typeId});
    for (final page in [nb.current!.page, readFile(id)]) {
      expect(boxOf(page).data!.text, contains('half typed'));
      expect(boxOf(page).conflicts.single.node!.text, contains('from there'));
    }
    expect(find.byKey(sheetCellEditorKey), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settleNotebooks(tester: t, notebooks: [nb]);
    await t.runAsync(() async {
      settings.dispose();
      await stop();
    });
  });
}
