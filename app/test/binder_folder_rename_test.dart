// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart' show RecoveryAiOrigin, RecoveryConsumed, RecoveryLanded;
import 'package:noted/src/save_trouble.dart' show TroubleKind;
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_mcp/noted_mcp.dart' show NotedLibrary;
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/folder_walk.dart' show debugAppleMode;
import 'support/binder_seams.dart';
import 'support/fake_cloud_folder_channel.dart';
import 'support/notebook_folder.dart';

// Binder folders take the binder's name and follow renames (task 6).


void main() {
  late Directory root;
  late Directory pages;
  late File binders;
  late File settingsFile;
  late List<Notebook> opened;
  late List<AppSettings> openedSettings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_folder_name');
    pages = Directory('${root.path}/pages');
    binders = File('${root.path}/app/binders.json');
    settingsFile = File('${root.path}/app/settings.json');
    opened = [];
    openedSettings = [];
  });

  tearDown(() async {
    for (final nb in [...opened]) {
      await nb.flush();
      nb.dispose();
    }
    opened.clear();
    for (final s in openedSettings) {
      s.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({String? pick}) {
    final settings = AppSettings(settingsFile);
    openedSettings.add(settings);
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: binders,
      settings: settings,
      pickFolder: pick == null ? null : () async => pick,
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    return nb;
  }

  String norm(String p) => p.replaceAll(r'\', '/');
  Directory binderRoot() => Directory('${root.path}/app/binders');
  String name(String path) => norm(path).split('/').last;
  Map<String, Object?> saved() => jsonDecode(binders.readAsStringSync()) as Map<String, Object?>;
  List<String> folders() => [
    if (binderRoot().existsSync())
      for (final e in binderRoot().listSync()) if (e is Directory) name(e.path),
  ]..sort();

  // Retitles the binder at [path] the way its cover does and waits for the rename.
  Future<void> retitle(Notebook nb, String path, String title) async {
    expect(await nb.updateBinder(path, title: title), isTrue);
    await nb.settleRenamesForTest();
  }

  // Runs replay passes and the rename queue until [ok] holds (a pass the rename
  // starts runs beside a test's own, which skips the pages it is on).
  Future<void> until(Notebook nb, bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await nb.settleRenamesForTest();
      await nb.recoverNowForTest();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  String pathOf(Notebook nb, String id) => nb.binders.firstWhere((b) => b.binder?.id == id).path;

  group('the folder follows the title', () {
    test('a title set and a title change rename the folder; numbers on a collision', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      expect(folders(), ['New binder']);
      await retitle(nb, a.path, 'Work');
      // The rename happened: the new folder is there and the old one is not.
      expect(folders(), ['Work']);
      final here = pathOf(nb, id);
      expect(name(here), 'Work');
      expect(File('$here/$binderFileName').existsSync(), isTrue);
      expect(nb.binders.single.available, isTrue);
      expect(nb.binders.single.binder!.title, 'Work');
      // The list names the new folder, the id follows it, and the move is recorded.
      await nb.recoverNowForTest();
      await nb.flush();
      final s = saved();
      expect((s['binders']! as List).map((p) => name(p as String)), ['Work']);
      expect((s['binderIds']! as Map).keys.map((p) => name(p as String)), ['Work']);
      expect(s['namedFolders'], {id: 'Work'}, reason: 'the id and the name Noted gave');
      expect(s.containsKey('folderRenames'), isFalse);
      // No recovery entry was kept under the old folder: the record is gone at once.
      expect(nb.folderMovesForTest, isEmpty);
      expect(s.containsKey('folderMoves'), isFalse);

      // The old name stays out of new names for the rest of the session (R-7).
      final b = await nb.createBinder();
      expect(name(b.path), 'New binder 2', reason: 'the old name is not reused in this session');
    });

    test('a long title: the second binder gets a numbered name of at most 80 units that is the title\'s name, also after a reload', () async {
      final long = 'L' * 90;
      final nb = make();
      await nb.load();
      final a = await nb.createBinder(name: long);
      final b = await nb.createBinder(name: long);
      expect(name(a.path), 'L' * 80);
      expect(name(b.path), '${'L' * 78} 2', reason: 'the number counts in the 80 units');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      for (final s in again.binders) {
        await retitle(again, s.path, long); // the title the folder was named for: nothing to rename
      }
      expect(folders()..sort(), ['${'L' * 78} 2', 'L' * 80]);
      expect(again.folderRenamesForTest, isEmpty);
    });

    test('a title that is taken gets Title 2, a change renames again', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final b = await nb.createBinder();
      await retitle(nb, a.path, 'Work');
      await retitle(nb, b.path, 'Work');
      expect(folders(), ['Work', 'Work 2']);
      await retitle(nb, pathOf(nb, b.binder!.id), 'Home');
      expect(folders(), ['Home', 'Work']);
      // Short titles are fine; a name that is the title already does nothing.
      await retitle(nb, pathOf(nb, a.binder!.id), 'work');
      expect(folders(), ['Home', 'Work'], reason: 'case only: no rename');
    });

    test('a name that is not a legal file name is made one', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await retitle(nb, a.path, 'Plans: 2027?');
      expect(folders(), ['Plans_ 2027_']);
    });

    test('a picked folder and an opened folder are never renamed', () async {
      final picked = await Directory('${root.path}/Elsewhere').create();
      final nb = make(pick: picked.path);
      await nb.load();
      final s = (await nb.newBinderInFolder())!;
      await retitle(nb, s.path, 'Work');
      expect(File('${picked.path}/$binderFileName').existsSync(), isTrue);
      expect(nb.namedFolderIdsForTest, isEmpty);
      expect(nb.binders.single.binder!.title, 'Work');
    });


    test('a folder the user renamed by hand is theirs: the id and the due record go', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await retitle(nb, a.path, 'Work');
      final p = pathOf(nb, id);
      await nb.flush();
      // The user renames the folder in the file manager.
      Directory(p).renameSync('${binderRoot().path}/Mine');
      final again = make();
      await again.load();
      await again.discoverBinders();
      await again.settleRenamesForTest();
      // The old list names a folder that is gone; the user's own name is found by id.
      await retitle(again, pathOf(again, id), 'Other');
      expect(folders(), ['Mine']);
      expect(again.namedFolderIdsForTest, isNot(contains(id)));
      expect(again.folderRenamesForTest, isEmpty);
    });
  });

  group('a page of the binder is open', () {
    test('no rename until it closes; edits before and after are both there after a restart', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      expect(nb.currentId, x);
      await nb.flush();
      await retitle(nb, a.path, 'Work');
      // The page is open: the folder keeps its name and the rename is due.
      expect(folders(), ['New binder']);
      expect(nb.folderRenamesForTest[id]!.to, 'Work');
      expect(nb.folderRenamesForTest[id]!.from, 'New binder');
      await nb.flush();
      expect((saved()['folderRenames']! as Map).keys, [id]);
      // Typing in the open page, then leaving it: the due rename runs.
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      await nb.createPage();
      await nb.settleRenamesForTest();
      expect(folders(), ['Work']);
      expect(nb.folderRenamesForTest, isEmpty);
      // Edit again at the new place, then restart: both edits are present.
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(120, 120, 0, 0));
      await nb.flush();
      final again = make();
      await again.load();
      await again.open(x);
      expect(again.current!.page.nodes.whereType<BoxRecord>(), hasLength(2));
      expect(name(pathOf(again, id)), 'Work');
    });

    test('a page opened while the job runs waits for it and is read from the new folder', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final done = nb.updateBinder(a.path, title: 'Work');
      // As soon as the title lands the job is queued and the binder counts as renaming.
      await done;
      final opening = nb.open(x);
      await opening;
      await nb.settleRenamesForTest();
      expect(folders(), ['Work']);
      expect(nb.currentId, x);
      expect(name(pathOf(nb, id)), 'Work');
    });
  });

  // Test 18: while the job waits for the folder's lock, nothing starts a page
  // save in the old folder, and removing the binder waits for the job.
  group('the lock wait of a rename', () {
    test('opening a page and creating one wait; nothing is written at the old folder', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        folderLocks: locks,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final before = File('$p/$x.canvas').readAsStringSync();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future); // the parent's lock: the job waits for it
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(p, title: 'Work'), isTrue);
      // The job is queued and waits for the lock: the binder counts as renaming.
      final opening = nb.open(x);
      Object? created;
      final making = nb.createPage(binderPath: p).then<void>((v) => created = v, onError: (Object e) => created = e);
      // no-fixed-wait: a negative check: nothing is opened while the job waits for its lock
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(nb.currentId, isNot(x), reason: 'the open waits for the rename');
      expect(created, isNull, reason: 'the new page is not opened before the rename');
      expect(File('$p/$x.canvas').readAsStringSync(), before);
      expect(Directory(p).listSync().whereType<File>().where((f) => f.path.endsWith('.canvas')), hasLength(1), reason: 'the new page waits: nothing is written at the old folder');
      gate.complete();
      await held;
      await opening;
      await making;
      await nb.settleRenamesForTest();
      await nb.flush();
      expect(Directory(p).existsSync(), isFalse, reason: 'nothing was written at the old folder, which is gone');
      final q = pathOf(nb, id);
      expect(name(q), 'Work');
      expect(created, isA<String>(), reason: 'the new page was made at the new folder');
      expect(File('$q/$created.canvas').existsSync(), isTrue);
      expect(nb.currentId, anyOf(x, created));
    });

    // A notebook whose parent folder lock the test can hold, with binder
    // "New binder" holding page x, and the open page elsewhere.
    Future<({Notebook nb, FolderLocks locks, BinderSection a, String x})> lockable({AiAccessService? service}) async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        aiAccess: service,
        folderLocks: locks,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      return (nb: nb, locks: locks, a: a, x: x);
    }

    test('a page delete that starts during the wait stops the job: nothing moves and the rename is due', () async {
      final t = await lockable();
      final gate = Completer<void>();
      final held = t.locks.run(binderRoot(), () => gate.future);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.delete(t.x); // starts while the job waits for the parent's lock
      gate.complete();
      await held;
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'the re-check at the lock turn saw the delete');
      expect(t.nb.folderRenamesForTest[t.a.binder!.id]?.to, 'Work');
    });

    test('a move into the binder that starts during the wait waits for the rename and lands at the new folder', () async {
      final t = await lockable();
      final other = t.nb.currentId!; // the open page, outside the binder
      final gate = Completer<void>();
      final held = t.locks.run(binderRoot(), () => gate.future);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      var moved = false;
      final move = t.nb.moveToLocation(other, binderPath: t.a.path).then((v) => moved = v);
      // no-fixed-wait: a negative check: the move is still waiting for the rename job
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(moved, isFalse);
      expect(File('${t.a.path}/$other.canvas').existsSync(), isFalse, reason: 'nothing is moved into the old folder');
      gate.complete();
      await held;
      await move;
      await t.nb.settleRenamesForTest();
      await t.nb.flush();
      expect(folders(), ['Work']);
      expect(File('${pathOf(t.nb, t.a.binder!.id)}/$other.canvas').existsSync(), isTrue);
      expect(Directory(t.a.path).existsSync(), isFalse);
    });

    test('an AI write that starts during the wait waits for the rename and lands at the new folder', () async {
      final data = await Directory('${root.path}/data').create();
      final service = AiAccessService(dataFolder: data);
      addTearDown(service.dispose);
      final t = await lockable(service: service);
      t.nb.aiApprover = (r) async => true;
      await t.nb.open(t.x);
      const codec = AiCodec();
      t.nb.current!.insertBox(
        BoxRecord.create(
          id: 'aibox',
          typeId: aiBoxTypeId,
          dataVersion: codec.dataVersion,
          bounds: const Bounds(40, 40, 400, 120),
          data: RawJson.encode(codec.encode(codec.create())),
          snapshotText: '',
          rev: 'r0',
        ),
      );
      await t.nb.flush();
      await t.nb.createPage();
      await t.nb.flush();
      final code = await service.issue(AiCodeTarget.box('aibox'), role: AiCodeRole.writer, label: 'Chat');
      await service.setWriterPermission('aibox', AiWriterPermission.full);
      final gate = Completer<void>();
      final held = t.locks.run(binderRoot(), () => gate.future);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      var done = false;
      final write = t.nb
          .handleAiLink(AiLinkWriteBox(code: code, session: 's1', app: 'Claude Code', box: 'aibox', mode: AiLinkMode.replace, content: 'hello there'))
          .then((r) {
            done = true;
            return r;
          });
      // no-fixed-wait: a negative check: the write is still waiting for the rename job
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(done, isFalse);
      gate.complete();
      await held;
      expect((await write).ok, isTrue);
      await t.nb.settleRenamesForTest();
      await t.nb.flush();
      expect(folders(), ['Work']);
      expect(File('${pathOf(t.nb, t.a.binder!.id)}/${t.x}.canvas').readAsStringSync(), contains('hello there'));
    });

    test('an open that waits for the rename does not replace a later open in another binder (R-3)', () async {
      final t = await lockable();
      final b = await t.nb.createBinder();
      final y = await t.nb.createPage(binderPath: b.path);
      await t.nb.createPage();
      await t.nb.flush();
      final gate = Completer<void>();
      final held = t.locks.run(binderRoot(), () => gate.future);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      final first = t.nb.open(t.x); // waits for the rename
      // no-fixed-wait: a negative check: the open of x is still waiting for the rename job
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await t.nb.open(y);
      expect(t.nb.currentId, y);
      t.nb.current!.insertBox(
        BoxRecord.create(id: 'typed', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(10, 10, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'typed', rev: 'r-typed'),
      );
      gate.complete();
      await held;
      await first;
      await t.nb.settleRenamesForTest();
      expect(t.nb.currentId, y, reason: 'the earlier open ended with its wait: y is still the page on screen');
      expect(t.nb.current!.page.nodes.any((n) => n.id == 'typed'), isTrue, reason: 'its unsaved edit is still there');
    });

    test('removing the binder waits for the job and then removes it at its new folder', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        folderLocks: locks,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      var removed = false;
      final removing = nb.removeBinder(a.path).then((_) => removed = true);
      // no-fixed-wait: a negative check: removal is still waiting for the rename job
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(removed, isFalse, reason: 'removal waits for the rename job');
      expect(nb.binders, hasLength(1));
      gate.complete();
      await held;
      await removing;
      await nb.settleRenamesForTest();
      expect(nb.binders, isEmpty, reason: 'the binder listed at its new folder was removed');
      expect(binderRoot().listSync().whereType<Directory>().map((d) => name(d.path)), ['Work'], reason: 'its folder stays on disk');
      expect((saved()['removedBinders'] as List?) ?? const [], contains(id));
    });
  });

  group('recovery entries kept under the old folder', () {
    test('an entry for a page of the binder is re-keyed to the new folder and replays there', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final text = File('$p/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'awaybox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'away', rev: 'r-away');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      final rs = nb.recoveryStoreForTest!;
      await rs.write(folder: p, page: edited, baseText: text, time: DateTime.now());
      await retitle(nb, p, 'Work');
      expect(folders(), ['Work']);
      final q = pathOf(nb, a.binder!.id);
      await until(nb, () => readPage(File('$q/$x.canvas').readAsStringSync()).node('awaybox') != null && nb.folderMovesForTest.isEmpty);
      expect(readPage(File('$q/$x.canvas').readAsStringSync()).node('awaybox'), isNotNull, reason: 'the kept edit landed at the new folder');
      expect(Directory(p).existsSync(), isFalse, reason: 'the old folder is never re-created');
      expect(rs.indexEntries.where((e) => norm(e.folder) == norm(p)), isEmpty);
      expect(nb.folderMovesForTest, isEmpty, reason: 'the record goes once no entry is left under the old folder');
      await nb.flush();
      expect(saved().containsKey('folderMoves'), isFalse);
    });

    test('an entry whose page is not at the new folder keeps the record, and nothing is made at the old one', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      // A page of this binder that has not arrived here (another device's sync).
      final stray = NotedPage.create(PageMeta.create(id: 'ffffffffffffffff', title: 'Not here yet', order: 0));
      final rs = nb.recoveryStoreForTest!;
      await rs.write(folder: p, page: stray, baseText: null, time: DateTime.now());
      await retitle(nb, p, 'Work');
      await nb.recoverNowForTest();
      await nb.recoverNowForTest();
      final id = a.binder!.id;
      expect(nb.folderMovesForTest[id]!.from.map(name), ['New binder']);
      expect(saved().containsKey('folderMoves'), isTrue);
      expect(Directory(p).existsSync(), isFalse, reason: 'the old folder is never re-created');
      expect(File('${pathOf(nb, id)}/ffffffffffffffff.canvas').existsSync(), isFalse, reason: 'nothing is made at the new folder');
      expect(rs.indexEntries.where((e) => norm(e.folder) == norm(p)), hasLength(1));
      // A new binder in the same session never takes the old folder.
      final b = await nb.createBinder();
      expect(name(b.path), 'New binder 2');
    });
  });

  group('another device renames the folder', () {
    test('this device finds the binder by id in its parent, lists it there and replays through folderMoves', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final text = File('$p/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'awaybox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'away', rev: 'r-away');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      await nb.recoveryStoreForTest!.write(folder: p, page: edited, baseText: text, time: DateTime.now());
      // The other device renamed the synced folder (here: the file manager does).
      final q = '${binderRoot().path}/Renamed elsewhere';
      Directory(p).renameSync(q);
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.discoveryIdle;
      // The binder is listed at the new folder, its kept edit has landed there, and the record is gone
      // (the list is swapped a step before the record is made: wait for the effect, not the swap).
      await until(
        nb,
        () =>
            nb.folderMovesForTest.isEmpty &&
            nb.binders.any((b) => name(b.path) == 'Renamed elsewhere') &&
            File('$q/$x.canvas').existsSync() &&
            File('$q/$x.canvas').readAsStringSync().contains('awaybox'),
      );
      expect(nb.binders.map((b) => name(b.path)), ['Renamed elsewhere']);
      expect(nb.binderMovedTo(nb.binders.single.path), isEmpty);
      expect(nb.binders.single.available, isTrue);
      expect(pathOf(nb, id), nb.binders.single.path);
      // The entry kept under the old folder landed at the new one; the old one is not made again.
      expect(readPage(File('$q/$x.canvas').readAsStringSync()).node('awaybox'), isNotNull);
      expect(Directory(p).existsSync(), isFalse);
      expect((saved()['binders']! as List).map((e) => name(e as String)), ['Renamed elsewhere']);
    });

    test('a folder that holds another binder resolves nothing: the listing stays and says where it went', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final b = await nb.createBinder();
      await nb.flush();
      // Binder A's folder goes; a sibling now holds binder B's file in a folder named like A's.
      Directory(a.path).deleteSync(recursive: true);
      final q = Directory('${binderRoot().path}/Other')..createSync();
      File('${b.path}/$binderFileName').copySync('${q.path}/$binderFileName');
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.discoveryIdle;
      expect(nb.binders.map((s) => s.path).contains(a.path), isTrue, reason: 'A stays listed where it was');
      expect(nb.binders.any((s) => name(s.path) == 'Other'), isFalse);
    });
  });

  // Test 13 and R-8: a kill between the move (step 3) and the swap (step 6),
  // then a restart, ends where a rename that was not interrupted ends.
  group('a kill between the move and the list write', () {
    // The state a restart reaches, free of paths: per binder (in list order) its
    // title and its pages (id, title, box ids), and the recovery entries left.
    List<Object?> signature(Notebook nb) {
      final out = <Object?>[];
      for (final b in nb.binders) {
        final pagesOf = <Object?>[];
        for (final f in Directory(b.path).listSync().whereType<File>().where((f) => f.path.endsWith('.canvas')).toList()
          ..sort((x, y) => x.path.compareTo(y.path))) {
          final pg = readPage(f.readAsStringSync());
          pagesOf.add([pg.meta.id, pg.meta.title, pg.nodes.map((n) => n.id).toList()..sort()]);
        }
        out.add([b.binder?.id, b.binder?.title, pagesOf]);
      }
      return out;
    }

    // Runs the scenario in a fresh root and returns what a restart shows. With
    // [kill] the process stops after the move (the hook throws), before the swap.
    Future<({List<Object?> signature, String folder, List<String> list, Map<String, Object?> file})> scenario(
      String title, {
      required bool kill,
    }) async {
      // The notebooks of an earlier run are done: none may look at the files being cleared.
      for (final old in [...opened]) {
        await old.flush();
        old.dispose();
      }
      opened.clear();
      if (binderRoot().existsSync()) binderRoot().deleteSync(recursive: true);
      if (pages.existsSync()) pages.deleteSync(recursive: true);
      for (final f in [binders, settingsFile]) {
        if (f.existsSync()) f.deleteSync();
      }
      final nb = make();
      await nb.load();
      final first = await nb.createBinder();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final text = File('$p/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'awaybox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'away', rev: 'r-away');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      // An edit kept in recovery from a second store, under the old folder.
      await nb.recoveryStoreForTest!.write(folder: p, page: edited, baseText: text, time: DateTime.now());
      if (kill) {
        nb.binderHook = (point, path) async {
          if (point == 'renamed-moved') throw StateError('killed after the move');
        };
      }
      expect(await nb.updateBinder(p, title: title), isTrue);
      await nb.settleRenamesForTest();
      if (kill) {
        nb.binderHook = null;
        // On disk: the folder moved, the list still names the old one.
        expect(Directory(p).existsSync(), isFalse);
        expect((saved()['binders']! as List).map((e) => name(e as String)), contains('New binder 2'));
      }
      // The restart: a new notebook over the same files; the old one is abandoned.
      final again = make();
      await again.load();
      await again.discoverBinders();
      await until(again, () => again.folderMovesForTest.isEmpty && again.binders.any((b) => b.binder?.id == id && b.available));
      await until(again, () => again.recoveryStoreForTest!.indexEntries.isEmpty);
      await again.flush();
      final here = pathOf(again, id);
      expect(first.binder!.id, isNot(id));
      // Ids are random per run: name each by its place in the signature.
      final text0 = jsonEncode(signature(again));
      final ids = RegExp(r'[0-9a-f]{16}').allMatches(text0).map((m) => m.group(0)!).toSet().toList();
      var normal = text0;
      for (var i = 0; i < ids.length; i++) {
        normal = normal.replaceAll(ids[i], 'id$i');
      }
      return (signature: [normal], folder: name(here), list: [for (final b in again.binders) name(b.path)], file: saved());
    }

    for (final c in [(title: 'Work', want: 'Work'), (title: 'Project.assets', want: 'Project_assets')]) {
      test('a kill after the move, then a restart: same as an uninterrupted rename (${c.title})', () async {
        final control = await scenario(c.title, kill: false);
        final killed = await scenario(c.title, kill: true);
        expect(killed.folder, c.want);
        expect(control.folder, c.want);
        expect(killed.signature, control.signature, reason: 'ids, titles, pages and the kept edit match');
        expect(killed.list, control.list, reason: 'the list keeps its order');
        // The kept edit landed at the new folder.
        expect(jsonEncode(killed.signature), contains('awaybox'));
        for (final f in [killed.file, control.file]) {
          expect(f.containsKey('folderRenames'), isFalse);
          expect(f.containsKey('folderMoves'), isFalse, reason: 'gone once replay settles');
          expect(((f['binderIds']! as Map).keys).map((k) => name(k as String)), contains(c.want));
        }
        expect(killed.file['removedBinders'], control.file['removedBinders']);
      });
    }
  });

  // Test 17: a keep after step 6 (a closed-page write queued before the move
  // that lands under the old folder).
  group('a keep after the swap', () {
    test('the record stays while the chain is busy; the late entry re-keys to the new folder', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        folderLocks: locks,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final text = File('$p/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'latebox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'late', rev: 'r-late');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      // After the swap and before the post-swap pass a save of the open page starts and
      // waits for its folder's lock: the save chain is busy through the swap.
      final gate = Completer<void>();
      Future<void>? held;
      nb.binderHook = (point, path) async {
        if (point != 'swapped') return;
        held = locks.run(pages, () => gate.future);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
        // no-fixed-wait: gives the save chain time to start its job; the lock held beside it never lets it end
        await Future<void>.delayed(const Duration(milliseconds: 100));
      };
      expect(await nb.updateBinder(p, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      nb.binderHook = null;
      final rs = nb.recoveryStoreForTest!;
      await nb.recoverNowForTest();
      expect(nb.folderMovesForTest.keys, [id], reason: 'kept while the save chain is busy, though no entry is left');
      // The late keep lands under the old folder.
      await rs.write(folder: p, page: edited, baseText: text, time: DateTime.now());
      gate.complete();
      await held;
      final q = pathOf(nb, id);
      await until(nb, () => readPage(File('$q/$x.canvas').readAsStringSync()).node('latebox') != null && nb.folderMovesForTest.isEmpty);
      expect(readPage(File('$q/$x.canvas').readAsStringSync()).node('latebox'), isNotNull);
      expect(Directory(p).existsSync(), isFalse, reason: 'the old folder is never re-created');
      expect(rs.indexEntries.where((e) => norm(e.folder) == norm(p)), isEmpty);
    });
  });

  // Test 6, marked entries: each is moved as an exact copy that keeps its mark.
  group('marked recovery entries under the old folder', () {
    // A binder with page x, and an edited copy of x kept under the old folder
    // with the extra [write] arguments; returns what a test needs.
    Future<({Notebook nb, String id, String p, String x, NotedPage edited, String text})> setup() async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final text = File('${a.path}/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'markedbox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'marked', rev: 'r-marked');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      return (nb: nb, id: a.binder!.id, p: a.path, x: x, edited: edited, text: text);
    }

    test('an AI-origin entry is moved with its origin', () async {
      final t = await setup();
      const origin = RecoveryAiOrigin(code: 'code1', hash: 'hash1', box: 'aibox', mode: 'append');
      final rs = t.nb.recoveryStoreForTest!;
      await rs.write(folder: t.p, page: t.edited, baseText: t.text, time: DateTime.now(), ai: origin);
      await retitle(t.nb, t.p, 'Work');
      await until(t.nb, () => rs.indexEntries.every((e) => name(e.folder) == 'Work'));
      expect(rs.indexEntries, hasLength(1));
      expect(rs.indexEntries.single.ai, origin, reason: 'the origin travels with the copy');
      await until(t.nb, () => t.nb.folderMovesForTest.isEmpty); // the pass after the re-key retires the record
      expect(Directory(t.p).existsSync(), isFalse);
      expect(t.nb.folderMovesForTest, isEmpty, reason: 'nothing is left under the old folder: the record goes, the held entry stays at the new one');
    });

    test('a settle-marked entry is moved with its mark and settles at the new folder', () async {
      final t = await setup();
      final rs = t.nb.recoveryStoreForTest!;
      await rs.write(folder: t.p, page: t.edited, baseText: t.text, time: DateTime.now(), landed: RecoveryLanded.settle(out: t.text));
      await retitle(t.nb, t.p, 'Work');
      await until(t.nb, () => rs.indexEntries.every((e) => name(e.folder) != 'New binder'));
      expect(rs.indexEntries.where((e) => name(e.folder) == 'New binder'), isEmpty);
      expect(Directory(t.p).existsSync(), isFalse, reason: 'the old folder is never re-created');
      expect(File('${pathOf(t.nb, t.id)}/${t.x}.canvas').readAsStringSync().contains('markedbox'), isFalse, reason: 'the marked edits are not applied again');
    });

    test('a merged copy is moved even where the new folder holds an entry of the page, and never waits', () async {
      final t = await setup();
      final rs = t.nb.recoveryStoreForTest!;
      final q = '${binderRoot().path}/Work';
      // An entry of the page already under the folder the binder is about to get.
      final other = BoxRecord.create(id: 'otherbox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(10, 10, 100, 40), data: RawJson.encode({'n': 2}), snapshotText: 'other', rev: 'r-other');
      final theirs = readPage(t.text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, other]));
      await rs.write(folder: q, page: theirs, baseText: t.text, time: DateTime.now());
      await rs.write(
        folder: t.p,
        page: t.edited,
        baseText: t.text,
        time: DateTime.now(),
        consumed: RecoveryConsumed(copyTime: DateTime.now().millisecondsSinceEpoch),
      );
      await retitle(t.nb, t.p, 'Work');
      await until(t.nb, () => rs.indexEntries.every((e) => name(e.folder) != 'New binder'));
      expect(rs.indexEntries.where((e) => name(e.folder) == 'New binder'), isEmpty, reason: 'moved at once, not waiting for the other entry');
      expect(Directory(t.p).existsSync(), isFalse);
    });

    test('R-10 is a twin only when the whole mark matches: a different decision keeps both entries', () async {
      final t = await setup();
      final rs = t.nb.recoveryStoreForTest!;
      final q = '${binderRoot().path}/Work';
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await rs.write(folder: q, page: t.edited, baseText: t.text, time: DateTime.now(), consumed: RecoveryConsumed(copyTime: stamp));
      await rs.write(
        folder: t.p,
        page: t.edited,
        baseText: t.text,
        time: DateTime.now(),
        consumed: RecoveryConsumed(copyTime: stamp, deleted: {'awaybox'}),
      );
      await retitle(t.nb, t.p, 'Work');
      await until(t.nb, () => rs.indexEntries.every((e) => name(e.folder) != 'New binder'));
      final here = rs.indexEntries.where((e) => name(e.folder) == 'Work').toList();
      expect(here, hasLength(2), reason: 'the decisions differ: neither stands for the other');
      expect(here.any((e) => e.consumed?.deleted.contains('awaybox') ?? false), isTrue, reason: 'the deletion decision survives');
    });
  });

  group('with the real file watchers', () {
    test('the rename runs, the old folder is not re-created and the page saves at the new one', () async {
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        watchFiles: true,
        watchDebounce: const Duration(milliseconds: 50),
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      await retitle(nb, p, 'Work');
      // The watchers' events for the move arrive and are handled.
      for (var i = 0; i < 10; i++) {
        // no-fixed-wait: lets the watcher events arrive; the old folder must never come back
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await nb.settleRenamesForTest();
      }
      expect(Directory(p).existsSync(), isFalse, reason: 'the old folder is never re-created');
      expect(folders(), ['Work']);
      final q = pathOf(nb, id);
      expect(nb.binders.single.available, isTrue);
      await nb.open(x);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      await nb.flush();
      expect(readPage(File('$q/$x.canvas').readAsStringSync()).nodes.whereType<BoxRecord>(), hasLength(1));
      expect(Directory(p).existsSync(), isFalse);
    });
  });

  // B2 and B3: the name Noted gave is what says the folder is still Noted's.
  group('the name Noted gave', () {
    test('a template binder, named after its template, follows a title that differs from it and one retyped at once', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final t = await nb.saveBinderAsTemplate(a.path, name: 'Weekly');
      final b = await nb.createBinderFromTemplateInDefault(t);
      expect(name(b.path), 'Weekly');
      expect(b.binder!.title, isNot('Weekly'), reason: 'the template binder carried its own title');
      expect(nb.namedFolderNamesForTest[b.binder!.id], 'Weekly');
      await retitle(nb, b.path, 'Work');
      expect(folders(), containsAll(['Work', 'New binder']));
      expect(folders(), isNot(contains('Weekly')));
      // Typed twice in a row: the folder follows the last title.
      final c = await nb.createBinderFromTemplateInDefault(t);
      expect(await nb.updateBinder(c.path, title: 'First'), isTrue);
      expect(await nb.updateBinder(pathOf(nb, c.binder!.id), title: 'Second'), isTrue);
      await nb.settleRenamesForTest();
      await until(nb, () => folders().contains('Second'));
      expect(folders(), contains('Second'));
      expect(folders(), isNot(contains('First')));
      expect(nb.namedFolderIdsForTest, contains(c.binder!.id));
    });

    test('a title that lands on a retry renames the folder, and the id survives a restart', () async {
      final seams = Seams();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        binderStoreFactory: (d) => SeamStore(d, seams),
        folderCheckInterval: Duration.zero,
        coverRetryFirst: const Duration(milliseconds: 60),
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage();
      await nb.flush();
      seams.failMoves = 100;
      expect(await nb.updateBinder(a.path, title: 'Work'), isFalse);
      expect(folders(), ['New binder']);
      seams.failMoves = 0;
      await until(nb, () => folders().contains('Work'));
      expect(folders(), ['Work'], reason: 'the retry landed the title and the folder followed');
      await until(nb, () => saved()['namedFolders'] is Map && (saved()['namedFolders']! as Map)[id] == 'Work'); // the list write follows the move
      expect(saved()['namedFolders'], {id: 'Work'});
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      expect(again.namedFolderNamesForTest, {id: 'Work'}, reason: 'the id and its name survive a restart');
      await retitle(again, pathOf(again, id), 'Home');
      expect(folders(), ['Home']);
    });

    test('a title that arrives from another device renames the folder', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage();
      await nb.flush();
      // Another device writes a new title into the binder file.
      final file = File('${a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'From elsewhere';
      file.writeAsStringSync(jsonEncode(json));
      await nb.checkBinderFile(file.path, force: true);
      await until(nb, () => folders().contains('From elsewhere'));
      expect(folders(), ['From elsewhere']);
      expect(name(pathOf(nb, id)), 'From elsewhere');
    });

    test('the old list form reads, and a name that is not one Noted gave drops the id', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await retitle(nb, a.path, 'Work');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final state = jsonDecode(binders.readAsStringSync()) as Map<String, Object?>;
      state['namedFolders'] = [id]; // the first form: ids only
      binders.writeAsStringSync(jsonEncode(state));
      Directory('${binderRoot().path}/Work').renameSync('${binderRoot().path}/Mine');
      final again = make();
      await again.load();
      await again.discoverBinders();
      await again.settleRenamesForTest();
      await retitle(again, pathOf(again, id), 'Other');
      expect(folders(), ['Mine'], reason: 'the user named it: not renamed');
      expect(again.namedFolderIdsForTest, isNot(contains(id)));
    });
  });

  // Step 7: the old folder is reported when it holds files after the swap.
  group('files left in the old folder', () {
    test('a file that appears in the old folder is reported and left alone', () async {
      final nb = make();
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      // A sync client or an appender puts a file in the old folder after the move.
      nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        Directory(p).createSync();
        File('$p/Inbox.md').writeAsStringSync('late line');
      };
      await retitle(nb, p, 'Work');
      nb.binderHook = null;
      await Future<void>.delayed(Duration.zero);
      expect(notices.where((n) => n.startsWith('Some files stayed in the old folder')), hasLength(1));
      expect(notices.single, contains('New binder'));
      expect(File('$p/Inbox.md').readAsStringSync(), 'late line', reason: 'nothing moved or deleted');
      expect(folders(), ['New binder', 'Work']);
    });

    test('nothing is reported when the old folder is gone', () async {
      final nb = make();
      final notices = <String>[];
      final sub = nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      await retitle(nb, a.path, 'Work');
      await Future<void>.delayed(Duration.zero);
      expect(notices, isEmpty);
    });
  });

  // Test 8: a binder code (and so its alias, which names the code) reaches the
  // same pages after the rename, in the app and in the MCP server's library.
  group('a binder code after the rename', () {
    test('the app and NotedLibrary.load grant the same pages', () async {
      final data = await Directory('${root.path}/data').create();
      final service = AiAccessService(dataFolder: data);
      addTearDown(service.dispose);
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        aiAccess: service,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      nb.aiApprover = (r) async => true;
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.setBinderAiAccess(a.path, AiAccess.privileged);
      await nb.flush();
      final code = await service.issue(AiCodeTarget.binder(id), role: AiCodeRole.reader, label: 'Binder');
      Future<List<String>> granted() async {
        final r = await nb.handleAiLink(AiLinkAccess(code: code, session: 's1', app: 'A', action: AiLinkAction.listPages));
        return ((r as AiLinkGranted).grant as AiLinkPagesGrant).pages.toList()..sort();
      }

      expect(await granted(), [x]);
      await retitle(nb, a.path, 'Work');
      expect(folders(), ['Work']);
      expect(await granted(), [x], reason: 'the same code reaches the same page at the new folder');
      await nb.flush();
      // The MCP server reads the saved files: it finds the binder's pages by id at the new folder.
      final library = await NotedLibrary.load(Directory('${root.path}/app'));
      expect(library.pages.map((p) => p.page.id), contains(x));
      expect(library.binders.map((b) => name(b.path)), ['Work']);
      expect(library.unusableBinders, isEmpty);
    });
  });

  // R-7, tests 16 and 19: names Noted makes while renames run.
  group('new binder names', () {
    test('R-7: the old name stays out of new names this session and is free after a restart', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await retitle(nb, a.path, 'Work');
      expect(folders(), ['Work']);
      final b = await nb.createBinder();
      expect(name(b.path), 'New binder 2', reason: 'not New binder, in this session');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      final c = await again.createBinder();
      expect(name(c.path), 'New binder', reason: 'after a restart nothing stale survives');
    });

    test('test 16: entries remain for the old folder, then a new binder does not take it', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final stray = NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Waits', order: 0));
      await nb.recoveryStoreForTest!.write(folder: a.path, page: stray, baseText: null, time: DateTime.now());
      await retitle(nb, a.path, 'Work');
      await nb.recoverNowForTest();
      expect(nb.folderMovesForTest, isNotEmpty);
      final b = await nb.createBinder();
      expect(name(b.path), isNot('New binder'), reason: 'the old folder is not taken while the record lists it');
      expect(Directory(a.path).existsSync(), isFalse);
      // And after a restart the record still keeps it out.
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      final c = await again.createBinder();
      expect(name(c.path), isNot('New binder'), reason: 'a record still lists it');
    });

    test('test 19: a new binder made while the job runs takes a number of its own and never shares the new folder', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final title = nb.updateBinder(a.path, title: 'Work');
      final made = nb.createBinder();
      expect(await title, isTrue);
      final b = await made;
      await nb.settleRenamesForTest();
      expect(name(b.path), isNot('Work'));
      expect(name(b.path), isNot('New binder'));
      expect(folders().toSet(), {'Work', name(b.path)});
      expect(folders(), hasLength(2));
    });
  });

  // R-6 and test 11: cover state moves with the binder.
  group('the cover follows the binder to its new folder', () {
    Notebook seamed(Seams seams) {
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        binderStoreFactory: (d) => SeamStore(d, seams),
        folderCheckInterval: Duration.zero,
        coverRetryFirst: const Duration(milliseconds: 60),
      );
      opened.add(nb);
      return nb;
    }

    test('R-6: a refused cover edit stays pending, and lands at the folder another device renamed', () async {
      final seams = Seams();
      final nb = seamed(seams);
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage();
      await nb.flush();
      seams.failMoves = 100;
      expect(await nb.updateBinder(a.path, description: 'Draft notes'), isFalse);
      expect(nb.coverPendingFor(a.path), hasLength(1));
      // Another device renames the folder.
      final q = '${binderRoot().path}/Work';
      Directory(a.path).renameSync(q);
      seams.failMoves = 0;
      await nb.checkFolders();
      await nb.discoverBinders();
      await until(nb, () => nb.binders.any((b) => b.binder?.id == id && name(b.path) == 'Work' && nb.coverPendingFor(b.path).isEmpty));
      expect(File('$q/$binderFileName').readAsStringSync(), contains('Draft notes'), reason: 'landed with no further typing');
      expect(nb.binders, hasLength(1));
    });

    test('test 11: text typed in the cover during the rename lands at the new folder', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage();
      await nb.flush();
      const base = (title: 'New binder', description: '', owner: '');
      var typed = (title: 'Work', description: '', owner: '');
      nb.registerCoverTyping(a.path, () => (text: typed, applied: base, shownId: id));
      nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        typed = (title: 'Work', description: 'typed while the folder moved', owner: '');
        // no-fixed-wait: lets the job run on while the user types; no condition to wait on
        await Future<void>.delayed(const Duration(milliseconds: 30));
      };
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue); // Enter
      await nb.settleRenamesForTest();
      nb.binderHook = null;
      final q = pathOf(nb, id);
      expect(name(q), 'Work');
      await nb.coverHidden(); // the cover is hidden: its typing is taken
      await until(nb, () => File('$q/$binderFileName').readAsStringSync().contains('typed while the folder moved'));
      expect(File('$q/$binderFileName').readAsStringSync(), allOf(contains('typed while the folder moved'), contains('Work')));
      nb.unregisterCoverTyping(a.path); // the cover still names the old folder
      expect(nb.binders, hasLength(1));
    });
  });

  // R-5(a): the record goes only after a complete listing.
  group('the record and an incomplete listing', () {
    test('a damaged leftover in the recovery folder keeps the record; once it is gone, the record goes', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final text = File('$p/$x.canvas').readAsStringSync();
      final box = BoxRecord.create(id: 'cutbox', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'cut', rev: 'r-cut');
      final edited = readPage(text).let((pg) => NotedPage.fromParts(pg.top, pg.meta, [...pg.nodes, box]));
      final rs = nb.recoveryStoreForTest!;
      final entry = await rs.write(folder: p, page: edited, baseText: text, time: DateTime.now());
      // A leftover that is cut short: the listing has problems and is not complete.
      final bad = File('${entry.file.path}.1-1.tmp')..writeAsStringSync('{ "cut');
      await retitle(nb, p, 'Work');
      for (var i = 0; i < 5; i++) {
        await nb.recoverNowForTest();
      }
      final q = pathOf(nb, id);
      expect(readPage(File('$q/$x.canvas').readAsStringSync()).node('cutbox'), isNotNull, reason: 'the entry itself landed at the new folder');
      expect(nb.folderMovesForTest.keys, [id], reason: 'a listing with problems never removes the record');
      bad.deleteSync();
      await until(nb, () => nb.folderMovesForTest.isEmpty);
      expect(nb.folderMovesForTest, isEmpty);
    });
  });

  // Test 21: an entry that waits keeps the record; a later rename extends it.
  group('a waiting entry across two renames', () {
    test('the record lists both old folders, and the entry re-keys once its page arrives', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      // A page of this binder that has not arrived here yet.
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Arrives later', order: 0));
      final rs = nb.recoveryStoreForTest!;
      await rs.write(folder: p, page: stray, baseText: null, time: DateTime.now());
      await retitle(nb, p, 'Work');
      await nb.recoverNowForTest();
      expect(nb.folderMovesForTest[id]!.from.map(name), ['New binder']);
      await retitle(nb, pathOf(nb, id), 'Home');
      await nb.recoverNowForTest();
      final m = nb.folderMovesForTest[id]!;
      expect(m.from.map(name), ['New binder', 'Work'], reason: 'the later rename extends from');
      expect(name(m.to), 'Home');
      expect(Directory(p).existsSync(), isFalse);
      expect(rs.indexEntries.where((e) => name(e.folder) == 'New binder'), hasLength(1));
      // Its page arrives by sync; the entry then lands at the binder's folder.
      final home = pathOf(nb, id);
      File('$home/eeeeeeeeeeeeeeee.canvas').writeAsStringSync(writePage(stray));
      for (var i = 0; i < 3; i++) {
        await nb.checkFile('$home/eeeeeeeeeeeeeeee.canvas'); // sync's watcher reports the arrived page
        await nb.settleRenamesForTest();
        await nb.recoverNowForTest();
      }
      expect(nb.folderMovesForTest, isEmpty);
      expect(File('$home/eeeeeeeeeeeeeeee.canvas').existsSync(), isTrue);
      expect(Directory(p).existsSync(), isFalse);
      expect(Directory('${binderRoot().path}/Work').existsSync(), isFalse);
    });
  });

  group('a different binder at an old folder (R-4)', () {
    test('does not capture the moved binder\'s waiting entries: they wait for A, and nothing is written into B', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Arrives later', order: 0));
      final rs = nb.recoveryStoreForTest!;
      await rs.write(folder: p, page: stray, baseText: null, time: DateTime.now());
      await retitle(nb, p, 'Work');
      await nb.recoverNowForTest();
      expect(nb.folderMovesForTest[id]!.from.map(name), ['New binder']);
      // Sync puts another binder at the old folder.
      Directory(p).createSync();
      File('$p/$binderFileName').writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      await nb.recoverNowForTest();
      expect(nb.binders.map((b) => name(b.path)), containsAll(['Work', 'New binder']), reason: 'B is listed at the old folder');
      expect(File('$p/eeeeeeeeeeeeeeee.canvas').existsSync(), isFalse, reason: 'A\'s kept page is not made inside B');
      expect(rs.indexEntries.where((e) => name(e.folder) == 'New binder'), hasLength(1), reason: 'the entry still waits for A\'s page');
      // The page arrives at A's folder: the entry lands there.
      final work = pathOf(nb, id);
      File('$work/eeeeeeeeeeeeeeee.canvas').writeAsStringSync(writePage(stray));
      for (var i = 0; i < 3; i++) {
        await nb.checkFile('$work/eeeeeeeeeeeeeeee.canvas');
        await nb.recoverNowForTest();
      }
      expect(File('$p/eeeeeeeeeeeeeeee.canvas').existsSync(), isFalse);
      expect(rs.indexEntries.where((e) => name(e.folder) == 'New binder'), isEmpty);
    });
  });

  group('the zip share check (R-7)', () {
    test('counts a kept edit that still waits under the folder the binder left', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Arrives later', order: 0));
      await nb.recoveryStoreForTest!.write(folder: a.path, page: stray, baseText: null, time: DateTime.now());
      await retitle(nb, a.path, 'Work');
      await nb.recoverNowForTest();
      expect(nb.recoveryStoreForTest!.indexEntries.any((e) => name(e.folder) == 'New binder'), isTrue, reason: 'the entry waits under the old folder');
      expect(nb.binderHasUnsavedEdits(pathOf(nb, id)), isTrue);
    });
  });

  // Test 20: step 5 fails after the move; the same session re-homes by id.
  group('a failed swap', () {
    test('the claim and the renaming mark are cleared and the folder check re-homes the binder', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      File? aside;
      // After the move the new folder's binder file is not there for a moment:
      // the swap finds no binder at the new folder and stops.
      nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        final f = File('$path/$binderFileName');
        aside = File('$path/$binderFileName.away')..writeAsBytesSync(f.readAsBytesSync());
        f.deleteSync();
      };
      expect(await nb.updateBinder(p, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      nb.binderHook = null;
      expect(Directory(p).existsSync(), isFalse);
      final q = '${binderRoot().path}/Work';
      expect(Directory(q).existsSync(), isTrue);
      // The binder file comes back; the listing still names the old folder.
      File('$q/$binderFileName').writeAsBytesSync(aside!.readAsBytesSync());
      aside!.deleteSync();
      await nb.checkFolders(); // P is gone: the section is missing
      await nb.discoverBinders(); // and found by id at the new folder
      await until(nb, () => nb.binders.any((b) => b.binder?.id == id && name(b.path) == 'Work' && b.available));
      await nb.flush();
      await until(nb, () => (saved()['binders']! as List).map((e) => name(e as String)).contains('Work'));
      expect((saved()['binders']! as List).map((e) => name(e as String)), ['Work']);
      expect(nb.binders, hasLength(1));
      // Neither the old name nor the claim is left behind: a new binder gets the next free name.
      final b = await nb.createBinder();
      expect(name(b.path), 'New binder 2');
    });
  });

  // A folder renamed by another device, found by discovery (R-8, R-9, R-6).
  group('a folder renamed elsewhere, followed by discovery', () {
    BoxRecord extra(String id) =>
        BoxRecord.create(id: id, typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'extra', rev: 'r-$id');

    test('an open page whose edits neither saved nor were kept stays open, and the move waits (R-1)', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.open(x);
      await nb.flush();
      // Recovery refuses a keep: a file where its folder should be.
      final recDir = nb.recoveryStoreForTest!.directory;
      if (recDir.existsSync()) recDir.deleteSync(recursive: true);
      File(recDir.path).writeAsStringSync('in the way');
      final newer = '${binderRoot().path}/Work';
      Directory(a.path).renameSync(newer);
      nb.current!.insertBox(extra('typed'));
      await nb.flush(); // the folder is gone: the save fails, and so does the keep
      expect(nb.trouble.kind, TroubleKind.recoveryFailing);
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(nb.currentId, x, reason: 'the editor was not dropped');
      expect(nb.current!.page.node('typed'), isNotNull, reason: 'the only copy of the edit is still on screen');
      expect(nb.binders.single.path, a.path, reason: 'the move waits');
      // Recovery works again: the next look follows the folder and keeps the edit.
      File(recDir.path).deleteSync();
      await nb.retrySave();
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(name(nb.binders.single.path), 'Work');
      await until(nb, () => File('$newer/$x.canvas').readAsStringSync().contains('typed'));
      final kept = (await nb.recoveryStoreForTest!.list()).entries.isNotEmpty;
      expect(File('$newer/$x.canvas').readAsStringSync().contains('typed') || nb.current?.page.node('typed') != null || kept, isTrue, reason: 'the edit is not lost');
    });

    test('an open page with edits kept under the old folder is not opened from the older file (R-6)', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.open(x);
      await nb.flush();
      final newer = '${binderRoot().path}/Work';
      Directory(a.path).renameSync(newer);
      nb.current!.insertBox(extra('typed'));
      await nb.flush(); // the folder is gone: the save fails and the edit is kept in recovery
      expect(nb.trouble.kind, TroubleKind.failing);
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      await until(nb, () => File('$newer/$x.canvas').readAsStringSync().contains('typed'));
      expect(name(pathOf(nb, id)), 'Work');
      expect(File('$newer/$x.canvas').readAsStringSync().contains('typed'), isTrue, reason: 'the kept edit landed in the new folder');
      await until(nb, () => nb.currentId == x);
      expect(nb.current!.page.node('typed'), isNotNull, reason: 'the page on screen has the kept edit');
      expect(nb.current!.readOnly, isFalse);
      expect((await nb.recoveryStoreForTest!.list()).entries, isEmpty);
    });

    test('a conflict copy that came with the folder is merged at once (R-8)', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final newer = '${binderRoot().path}/Work';
      Directory(a.path).renameSync(newer);
      final original = readPage(File('$newer/$x.canvas').readAsStringSync());
      final copy = File('$newer/$x-DESKTOP-4QK2N8L.canvas');
      copy.writeAsStringSync(writePage(NotedPage.fromParts(original.top, original.meta, [...original.nodes, extra('fromcopy')])));
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(name(pathOf(nb, id)), 'Work', reason: 'the binder was followed');
      expect(copy.existsSync(), isFalse, reason: 'the copy was merged, with no later file event');
      expect(readPage(File('$newer/$x.canvas').readAsStringSync()).node('fromcopy'), isNotNull);
    });
  });

  group('the file the user chose for a page with a twin id (R-9)', () {
    test('stays the chosen file after the folder is renamed elsewhere, also while the page is open', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final original = readPage(File('${a.path}/$x.canvas').readAsStringSync());
      final alt = File('${a.path}/alternate.canvas');
      final box = BoxRecord.create(id: 'fromalt', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'alt', rev: 'r-alt');
      alt.writeAsStringSync(writePage(NotedPage.fromParts(original.top, original.meta, [...original.nodes, box])));
      await nb.adoptUnlistedPageFile(alt.path, x);
      await nb.open(x);
      expect(nb.current!.page.node('fromalt'), isNotNull, reason: 'the chosen file is the one open');
      Directory(a.path).renameSync('${binderRoot().path}/Work');
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(name(pathOf(nb, id)), 'Work');
      expect(nb.currentId, x);
      expect(nb.current!.page.node('fromalt'), isNotNull, reason: 'the same file is open again, not <id>.canvas');
      expect(nb.current!.readOnly, isFalse);
    });
  });

  // R-10 negatives: a writable binder is re-homed only on a clear single match.
  group('a folder renamed elsewhere is not followed when it is not clear', () {
    test('the old folder still holds a page file', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      File('$p/$x.canvas').copySync('${root.path}/keep.canvas');
      Directory(p).renameSync('${binderRoot().path}/Work');
      Directory(p).createSync();
      File('${root.path}/keep.canvas').copySync('$p/$x.canvas'); // a page file is left behind
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(nb.binders.map((b) => b.path), [p], reason: 'not a rename: the listing stays');
    });

    test('the new folder has an unreadable binder file', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      Directory(p).renameSync('${binderRoot().path}/Work');
      File('${binderRoot().path}/Work/$binderFileName').writeAsStringSync('{ not json');
      await nb.checkFolders();
      await nb.discoverBinders();
      await nb.settleRenamesForTest();
      expect(nb.binders.map((b) => b.path), [p], reason: 'the folder is not known to hold this binder');
    });
  });

  // A name that is the folder itself (a twin on this file system) is no rename.
  test('a target that is the binder folder itself is not renamed to "Name 2"', () async {
    final nb = make();
    await nb.load();
    final a = await nb.createBinder();
    await nb.createPage(binderPath: a.path);
    await nb.createPage();
    await nb.flush();
    try {
      Link('${binderRoot().path}/Work').createSync(a.path);
    } on FileSystemException {
      return; // no permission for a link here: the identity check can't be set up
    }
    expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
    await nb.settleRenamesForTest();
    expect(Directory('${binderRoot().path}/Work 2').existsSync(), isFalse);
    expect(name(pathOf(nb, a.binder!.id)), 'New binder');
    expect(nb.folderRenamesForTest, isEmpty, reason: 'nothing is owed: the name is this folder');
  });

  // Test 12: two devices rename the same folder.
  group('two devices rename the same folder', () {
    Notebook device2() {
      final settings = AppSettings(File('${root.path}/app2/settings.json'));
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(Directory('${root.path}/pages2')),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app2/binders.json'),
        settings: settings,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      return nb;
    }

    // Device 1 renames to [first] (then [second]); device 2, which kept the old
    // listing and owes a rename to "Work", starts afterwards.
    Future<void> run(String first, String? second) async {
      final one = make();
      await one.load();
      final a = await one.createBinder();
      final id = a.binder!.id;
      final x = await one.createPage(binderPath: a.path);
      await one.createPage();
      await one.flush();
      // Device 2's copy of the app state, with its own due record.
      Directory('${root.path}/app2').createSync(recursive: true);
      final state = jsonDecode(binders.readAsStringSync()) as Map<String, Object?>;
      state['folderRenames'] = {id: {'from': 'New binder', 'to': 'Work'}};
      File('${root.path}/app2/binders.json').writeAsStringSync(jsonEncode(state));
      await retitle(one, a.path, first);
      if (second != null) await retitle(one, pathOf(one, id), second);
      final target = second ?? first;
      expect(folders(), [target]);
      final two = device2();
      await two.load();
      await two.discoverBinders();
      await until(two, () => two.binders.any((b) => b.binder?.id == id && b.available));
      await until(two, () => two.folderRenamesForTest.isEmpty);
      await two.flush();
      final listed = two.binders.where((b) => b.binder?.id == id).toList();
      expect(listed, hasLength(1), reason: 'one listing, no duplicate');
      expect(name(listed.single.path), target, reason: 'found by id at the folder device 1 made');
      expect(File('${listed.single.path}/$x.canvas').existsSync(), isTrue);
      expect(folders(), [target], reason: 'nothing was created or deleted');
    }

    test('the same target', () => run('Work', null));
    test('different targets', () => run('Work', 'Home'));
  });

  // R-9: renames run only after the launch load and its list hold.
  group('a rename due at launch', () {
    // Leaves a due rename ("New binder" to "Work") with no page of the binder
    // open: the first job timed out on the parent's lock.
    Future<String> dueAtQuit() async {
      Notebook.pairLockLimit = const Duration(milliseconds: 100);
      Notebook.pairRetryDelay = const Duration(milliseconds: 10);
      addTearDown(() {
        Notebook.pairLockLimit = const Duration(seconds: 5);
        Notebook.pairRetryDelay = const Duration(milliseconds: 500);
      });
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        folderLocks: locks,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      gate.complete();
      await held;
      expect(nb.folderRenamesForTest[a.binder!.id]?.to, 'Work');
      await nb.flush();
      expect(saved()['folderRenames'], isNotNull);
      nb.dispose();
      opened.remove(nb);
      return a.binder!.id;
    }

    test('it runs right after the list is read, not during the load', () async {
      final id = await dueAtQuit();
      final seen = <String>[];
      final again = make();
      again.binderHook = (point, path) async {
        if (point == 'settings-loaded') seen.add(folders().join(','));
      };
      await again.load();
      expect(seen, ['New binder'], reason: 'nothing moved before the load reached the list');
      await until(again, () => folders().contains('Work'));
      expect(name(pathOf(again, id)), 'Work');
    });

    test('a launch whose list could not be read moves nothing until the retry adopts it', () async {
      final id = await dueAtQuit();
      final good = binders.readAsBytesSync();
      binders.deleteSync();
      Directory(binders.path).createSync(); // a folder where the list should be: unreadable
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'nothing moves while the list is held');
      Directory(binders.path).deleteSync();
      binders.writeAsBytesSync(good);
      expect(await again.retrySettings(), isTrue);
      await until(again, () => folders().contains('Work'));
      expect(name(pathOf(again, id)), 'Work');
    });

    test('a binder that holds the first page waits until a page elsewhere is opened', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await retitle(nb, a.path, 'Work'); // x is open: due
      expect(folders(), ['New binder']);
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      if (again.currentId == x) {
        expect(folders(), ['New binder'], reason: 'the first page is the binder\'s: no move');
        await again.createPage();
        await again.settleRenamesForTest();
      }
      expect(folders(), ['Work']);
    });
  });

  // Test 10: every precondition refuses the rename and records it as due; the
  // rename runs once the work ends.
  group('a rename waits for the work that needs the folder', () {
    // A binder "New binder" with a page that is not open, and the one title.
    Future<({Notebook nb, BinderSection a, String x, String id})> idle({Notebook? using}) async {
      final nb = using ?? make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      return (nb: nb, a: a, x: x, id: a.binder!.id);
    }

    // Retitles while [held] is true, expects the folder unchanged and due, then
    // [release]s and expects the rename.
    Future<void> refusedThenRuns(Notebook nb, String path, String id, Future<void> Function() release) async {
      expect(await nb.updateBinder(path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      expect(folders(), contains('New binder'), reason: 'refused while the work runs');
      expect(folders(), isNot(contains('Work')));
      expect(nb.folderRenamesForTest[id]?.to, 'Work', reason: 'recorded as due');
      await release();
      await until(nb, () => folders().contains('Work'));
      expect(folders(), contains('Work'));
      expect(nb.folderRenamesForTest, isEmpty);
    }

    test('a .zip export of the binder', () async {
      final t = await idle();
      final gate = Completer<void>();
      final job = t.nb.holdBinderForZip(t.a.path, () => gate.future);
      await refusedThenRuns(t.nb, t.a.path, t.id, () async {
        gate.complete();
        await job;
      });
    });

    test('a page move that is running', () async {
      final nb = make();
      await nb.load();
      // The destination binder: no page of it is busy, only the move holds it.
      final a = await nb.createBinder();
      final b = await nb.createBinder();
      final x = await nb.createPage(binderPath: b.path);
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      nb.syncHook = (point, path) async {
        if (point == 'move-before-rename') await gate.future;
      };
      final move = nb.moveToLocation(x, binderPath: a.path);
      // no-fixed-wait: a negative check: the folder is refused while the move holds it
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(nb.renameBlockerForTest(a.path), contains('moving a page'));
      gate.complete();
      await move;
      expect(nb.renameBlockerForTest(a.path), isNull);
      await retitle(nb, pathOf(nb, a.binder!.id), 'Work');
      expect(folders(), contains('Work'));
    });

    test('originals kept by a copy-and-keep move, until they are deleted', () async {
      final nb = make();
      final t = await idle(using: nb);
      final b = await nb.createBinder();
      await nb.flush();
      Notebook.forceCopyMoveForTest = true;
      addTearDown(() => Notebook.forceCopyMoveForTest = false);
      CopiedMove? kept;
      try {
        await nb.moveToLocation(t.x, binderPath: b.path);
      } on OriginalsKeptException catch (e) {
        kept = e.move;
      }
      expect(kept, isNotNull);
      Notebook.forceCopyMoveForTest = false;
      await refusedThenRuns(nb, t.a.path, t.id, () async {
        await nb.deleteOriginals(kept!);
      });
    });

    test('a template operation', () async {
      final nb = make();
      final t = await idle(using: nb);
      final gate = Completer<void>();
      nb.templateStepHook = (step) async {
        if (step == 'sweep') await gate.future;
      };
      final listing = nb.listTemplates(TemplateKind.page, binderPath: t.a.path);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await refusedThenRuns(nb, t.a.path, t.id, () async {
        gate.complete();
        await listing;
      });
    });

    test('an AI write that waits for approval', () async {
      final data = await Directory('${root.path}/data').create();
      final service = AiAccessService(dataFolder: data);
      addTearDown(service.dispose);
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(
        PageStore(pages),
        buildModules(aiAccess: service),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: settings,
        aiAccess: service,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      final t = await idle(using: nb);
      // An AI box on a page of the binder; the open page is another one.
      await nb.open(t.x);
      const codec = AiCodec();
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'aibox',
          typeId: aiBoxTypeId,
          dataVersion: codec.dataVersion,
          bounds: const Bounds(40, 40, 400, 120),
          data: RawJson.encode(codec.encode(codec.create())),
          snapshotText: '',
          rev: 'r0',
        ),
      );
      await nb.flush();
      await nb.createPage();
      await nb.flush();
      final code = await service.issue(AiCodeTarget.box('aibox'), role: AiCodeRole.writer, label: 'Chat');
      await service.setWriterPermission('aibox', AiWriterPermission.full);
      await service.setAskBeforeWrite('aibox', true);
      final answer = Completer<bool>();
      var asking = false;
      nb.aiApprover = (r) {
        if (!r.perWrite) return Future.value(true);
        asking = true;
        return answer.future;
      };
      final write = nb.handleAiLink(
        AiLinkWriteBox(code: code, session: 's1', app: 'Claude Code', box: 'aibox', mode: AiLinkMode.replace, content: 'hello'),
      );
      for (var i = 0; i < 100 && !asking; i++) {
        // no-fixed-wait: bounded poll for the question to be asked (it has no event to wait on)
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(asking, isTrue, reason: 'the write is waiting for the user');
      await refusedThenRuns(nb, t.a.path, t.id, () async {
        answer.complete(true);
        expect((await write).ok, isTrue);
      });
    });

    test('a folder-access entry inside the binder (B6)', () async {
      final access = File('${root.path}/app/folder-access.json');
      final channel = FakeCloudFolderChannel();
      final f = IcloudFolders(channel: channel, file: access, platform: CloudPlatform.macos);
      addTearDown(f.dispose);
      await f.start();
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: AppSettings(settingsFile)..let(openedSettings.add),
        icloud: f,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      final t = await idle(using: nb);
      final inner = await Directory('${t.a.path}/Sub').create();
      channel.ubiquitous.add(inner.resolveSymbolicLinksSync());
      await f.pick(pickDirectory: () async => inner.path);
      expect(f.entries.any((e) => e.path.endsWith('Sub')), isTrue);
      expect(await nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      expect(nb.folderRenamesForTest[t.id]?.to, 'Work');
    });

    test('on Apple, a parent outside every live folder-access entry', () async {
      debugAppleMode = true;
      addTearDown(() => debugAppleMode = null);
      final access = File('${root.path}/app/folder-access.json');
      final f = IcloudFolders(channel: FakeCloudFolderChannel(), file: access, platform: CloudPlatform.macos);
      addTearDown(f.dispose);
      await f.start();
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: binders,
        settings: AppSettings(settingsFile)..let(openedSettings.add),
        icloud: f,
        folderCheckInterval: Duration.zero,
      );
      opened.add(nb);
      final t = await idle(using: nb);
      expect(await nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'no live entry holds the binders folder');
      expect(nb.folderRenamesForTest[t.id]?.to, 'Work');
    });
  });

  group('after a restart', () {
    test('a binder listed under its new folder is found there; the upgrade step admits only default names in the default folder', () async {
      final picked = await Directory('${root.path}/Elsewhere/New binder 7').create(recursive: true);
      final nb = make(pick: picked.path);
      await nb.load();
      final own = await nb.createBinder();
      final theirs = (await nb.newBinderInFolder())!;
      await nb.flush();
      // Take the field away, as a list written before this build has it.
      final file = saved()..remove('namedFolders');
      binders.writeAsStringSync(jsonEncode(file));
      final again = make();
      await again.load();
      expect(again.namedFolderIdsForTest, {own.binder!.id}, reason: 'only the one in the default binder folder, with a default name');
      expect(theirs.binder!.id, isNot(own.binder!.id));
      expect(saved().containsKey('namedFolders'), isTrue, reason: 'the field closes the step');
      await retitle(again, pathOf(again, own.binder!.id), 'Work');
      await retitle(again, pathOf(again, theirs.binder!.id), 'Mine');
      expect(folders(), ['Work']);
      expect(picked.existsSync(), isTrue, reason: 'a picked folder is never renamed');
    });

    test('a rename that was due at quit runs at the next launch', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.flush();
      await retitle(nb, a.path, 'Work');
      expect(folders(), ['New binder']);
      await nb.flush();
      expect(saved()['folderRenames'], isNotNull);
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      // The first page shown at launch is the binder's (its tree is first), or
      // another; either way the rename runs once no page of the binder is open.
      if (again.currentId == x) await again.createPage();
      await again.settleRenamesForTest();
      expect(folders(), ['Work']);
      expect(name(pathOf(again, id)), 'Work');
    });
  });
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
