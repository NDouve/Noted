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

  // The list names [to] (the folder renamed by hand to it) in place of [from], as
  // binders.json can when the user moves a binder and opens it again.
  void relist(String from, String to) {
    final state = jsonDecode(binders.readAsStringSync()) as Map<String, Object?>;
    final list = (state['binders'] as List).cast<String>();
    final old = list.firstWhere((p) => name(p) == name(from));
    final fresh = '${old.substring(0, old.length - name(old).length)}$to';
    Directory(old).renameSync(fresh);
    state['binders'] = [for (final p in list) p == old ? fresh : p];
    final ids = (state['binderIds'] as Map).cast<String, Object?>();
    state['binderIds'] = {for (final e in ids.entries) e.key == old ? fresh : e.key: e.value};
    binders.writeAsStringSync(jsonEncode(state));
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
      nb.dispose();
      opened.remove(nb);
      relist(p, 'Mine'); // the list points at the user's folder (the list, not a re-home, carries it)
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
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

    // Approved test 18, revised: work that starts after the request waits and
    // then runs at the new folder.
    test('a page delete that starts after the request waits for the rename and deletes at the new folder', () async {
      final t = await lockable();
      final gate = Completer<void>();
      final held = t.locks.run(binderRoot(), () => gate.future);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      var deleted = false;
      final del = t.nb.delete(t.x).then((_) => deleted = true);
      // no-fixed-wait: a negative check: the delete is still waiting for the rename job
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(deleted, isFalse);
      expect(File('${t.a.path}/${t.x}.canvas').existsSync(), isTrue, reason: 'nothing is deleted at the old folder');
      gate.complete();
      await held;
      await del;
      await t.nb.settleRenamesForTest();
      expect(folders(), ['Work']);
      expect(File('${pathOf(t.nb, t.a.binder!.id)}/${t.x}.canvas').existsSync(), isFalse, reason: 'deleted at the new folder');
    });

    test('a delete that is running when the rename is requested makes the rename due, and it runs after the delete', () async {
      final t = await lockable();
      final reached = Completer<void>();
      final release = Completer<void>();
      t.nb.syncHook = (point, path) async {
        if (point == 'delete-before-unlink') {
          if (!reached.isCompleted) reached.complete();
          await release.future;
        }
      };
      final del = t.nb.delete(t.x);
      await reached.future.timeout(const Duration(seconds: 5), onTimeout: () {});
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'a delete in flight blocks the rename');
      expect(t.nb.folderRenamesForTest[t.a.binder!.id]?.to, 'Work');
      release.complete();
      await del;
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

  // Reload equivalence kills K1 to K4 (the note's "Reload equivalence"): the
  // process stops after the step-2 write (K1), after the `moving` write (K2),
  // after the move (K3) and after the list write (K4); each is restarted and
  // compared with a control notebook that renamed without interruption.
  group('a kill during the rename', () {
    // The state a restart reaches, free of paths: per binder (in list order) its
    // title and its pages (id, title, box ids).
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

    Future<({List<Object?> signature, String folder, List<String> list, Map<String, Object?> file, bool pExists})> scenario(
      String title, {
      String? killAt,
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
      await nb.createBinder();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      final p = a.path;
      if (killAt != null) {
        nb.binderHook = (point, path) async {
          if (point == killAt) throw StateError('killed at $killAt');
        };
      }
      expect(await nb.updateBinder(p, title: title), isTrue);
      await nb.settleRenamesForTest();
      nb.binderHook = null;
      nb.dispose(); // the process is gone: only the files remain
      opened.remove(nb);
      final pExists = Directory(p).existsSync();
      // The restart: a new notebook over the same files.
      final again = make();
      await again.load();
      await until(again, () => again.binders.any((b) => b.binder?.id == id && b.available && name(b.path) != 'New binder 2' || folders().contains('Work')));
      await until(again, () => again.folderRenamesForTest.isEmpty);
      await again.flush();
      final here = pathOf(again, id);
      final text0 = jsonEncode(signature(again));
      final ids = RegExp(r'[0-9a-f]{16}').allMatches(text0).map((m) => m.group(0)!).toSet().toList();
      var normal = text0;
      for (var i = 0; i < ids.length; i++) {
        normal = normal.replaceAll(ids[i], 'id$i');
      }
      return (signature: [normal], folder: name(here), list: [for (final b in again.binders) name(b.path)], file: saved(), pExists: pExists);
    }

    for (final k in [
      (name: 'K1 after the step-2 write', at: 'rename-due-written', pStays: true),
      (name: 'K2 after the moving write', at: 'rename-attempt', pStays: true),
      (name: 'K3 after the move', at: 'renamed-moved', pStays: false),
      (name: 'K4 after the list write', at: 'swapped', pStays: false),
    ]) {
      test('${k.name}: a restart ends where an uninterrupted rename ends', () async {
        final control = await scenario('Work');
        final killed = await scenario('Work', killAt: k.at);
        expect(killed.pExists, k.pStays, reason: 'where the process stopped');
        expect(killed.folder, 'Work');
        expect(control.folder, 'Work');
        expect(killed.signature, control.signature, reason: 'ids, titles and pages match');
        expect(killed.list, control.list, reason: 'the list keeps its order');
        for (final f in [killed.file, control.file]) {
          expect(f.containsKey('folderRenames'), isFalse);
          expect(f.containsKey('folderMoves'), isFalse);
          expect(((f['binderIds']! as Map).keys).map((k) => name(k as String)), contains('Work'));
        }
        expect((killed.file['namedFolders'] as Map).values.toList()..sort(), (control.file['namedFolders'] as Map).values.toList()..sort());
        expect(killed.file['removedBinders'], control.file['removedBinders']);
      });
    }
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

    // S7 (reviewer 4): a title that arrives from a file change records the
    // rename as due and flagged; only the launch request and the command act.
    test('S7: a title that arrives from another device is due and flagged; a page open does not rename; the next launch does', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage();
      await nb.flush();
      // Another device writes a new title into the binder file.
      final file = File('${a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'From elsewhere';
      file.writeAsStringSync(jsonEncode(json));
      await nb.checkBinderFile(file.path, force: true);
      await until(nb, () => nb.folderRenamesForTest[id]?.to == 'From elsewhere');
      expect(nb.folderRenamesForTest[id]?.to, 'From elsewhere');
      expect(nb.isRemoteDueForTest(id), isTrue);
      // A page open elsewhere and back, and a replay pass: no rename.
      await nb.open(x);
      await nb.createPage();
      await nb.flush();
      await until(nb, () => false);
      expect(folders(), ['New binder'], reason: 'only the launch request and the command act on it');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      // A restart: the flag is not stored, so the launch renames.
      final again = make();
      await again.load();
      await until(again, () => folders().contains('From elsewhere'));
      expect(folders(), ['From elsewhere']);
      expect(name(pathOf(again, id)), 'From elsewhere');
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
      relist('${binderRoot().path}/Work', 'Mine');
      final again = make();
      await again.load();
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
