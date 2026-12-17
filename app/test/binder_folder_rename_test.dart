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
import 'package:noted/src/binder_zip/binder_zip_flow.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted/src/icloud_folders.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart' show UserQuestion;
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_mcp/noted_mcp.dart' show NotedLibrary;
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/folder_walk.dart' show debugAppleMode;
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;
import 'support/binder_seams.dart';
import 'support/fake_cloud_folder_channel.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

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

  // Revision 2 of the design note: S1, S4, S5, S8, the checked writes, the fit
  // rule, the move's source checks, and the command.
  group('revision 2', () {
    Future<({Notebook nb, BinderSection a, String id, String x})> started() async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final x = await nb.createPage(binderPath: a.path);
      await nb.createPage();
      await nb.flush();
      return (nb: nb, a: a, id: a.binder!.id, x: x);
    }

    test('S1: an entry kept under the folder makes the rename due with its reason; once it is gone the rename runs', () async {
      final t = await started();
      final stray = NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Waits', order: 0));
      final entry = await t.nb.recoveryStoreForTest!.write(folder: t.a.path, page: stray, baseText: null, time: DateTime.now());
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'nothing moves while an entry is kept under the folder');
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      expect(t.nb.folderRenameState(t.a.path).dueWhy, 'Kept edits of this binder are waiting to be saved.');
      await t.nb.recoveryStoreForTest!.delete(entry);
      await until(t.nb, () => folders().contains('Work'));
      expect(folders(), ['Work'], reason: 'the retry after the pass that retired the entry');
    });

    test('S1: a listing with a problem keeps the rename due', () async {
      final t = await started();
      // A file in the recovery folder that can't be read is a listing problem.
      final dir = Directory(t.nb.recoveryStoreForTest!.directory.path)..createSync(recursive: true);
      File('${dir.path}/zz-unreadable.json').writeAsStringSync('{ not json');
      await t.nb.recoverNowForTest();
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
    });

    test('reviewer 2: when the step-2 list write fails nothing moves; a later look retries', () async {
      final t = await started();
      final block = Directory('${binders.path}.tmp')..createSync(); // the list can't be published
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work', reason: 'due in memory');
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
      block.deleteSync();
      await t.nb.createPage(); // a page opened elsewhere looks at the due rename
      await until(t.nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
    });

    test('the due record and `moving` are on disk before the folder moves', () async {
      final t = await started();
      final seen = <Map<String, Object?>?>[];
      t.nb.binderHook = (point, path) async {
        if (point == 'rename-due-written' || point == 'rename-attempt') {
          seen.add(((saved()['folderRenames'] as Map?)?[t.id] as Map?)?.cast<String, Object?>());
        }
      };
      await retitle(t.nb, t.a.path, 'Work');
      expect(seen, hasLength(2));
      expect(seen[0], {'from': 'New binder', 'to': 'Work'}, reason: 'step 2');
      expect(seen[1], {'from': 'New binder', 'to': 'Work', 'moving': 'Work'}, reason: 'step 3, before the move');
      expect(saved().containsKey('folderRenames'), isFalse, reason: 'cleared by the one write of step 7');
    });

    test('fit: Work becomes Workshop, Work 2 becomes Workshop, and nothing is due after a restart', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final b = await nb.createBinder();
      await nb.createPage();
      await nb.flush();
      await retitle(nb, a.path, 'Work');
      await retitle(nb, b.path, 'Work');
      expect(folders(), ['Work', 'Work 2']);
      await retitle(nb, pathOf(nb, a.binder!.id), 'Workshop');
      expect(folders(), ['Work 2', 'Workshop'], reason: 'a title prefix does not fit');
      await retitle(nb, pathOf(nb, b.binder!.id), 'Workshop');
      expect(folders(), ['Workshop', 'Workshop 2'], reason: 'Work 2 does not fit Workshop either');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      expect(folders(), ['Workshop', 'Workshop 2']);
      expect(again.folderRenamesForTest, isEmpty);
    });

    test('R2-R-7: a title that ends in a long number renames, and the app loads after a restart', () async {
      final t = await started();
      await retitle(t.nb, t.a.path, 'Project 123456789012345678901234');
      expect(folders(), ['Project 123456789012345678901234']);
      await t.nb.flush();
      t.nb.dispose();
      opened.remove(t.nb);
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      expect(again.binders.single.available, isTrue);
      expect(folders(), ['Project 123456789012345678901234']);
      expect(again.folderRenamesForTest, isEmpty);
    });

    test('R2-R-10: where the budget cuts the name, creation fits and nothing is due after a restart', () async {
      final nb = make();
      nb.budgetOnAnyPlatformForTest = true;
      await nb.load();
      // The room: 259 - parent - 1 - (the binder file + 1): the root is made long enough to cut an 80-unit title.
      final room = 259 - binderRoot().path.length - 1 - (binderFileName.length + 1);
      final title = 'T' * 80;
      final want = room < 80 ? 'T' * room : title;
      final a = await nb.createBinder(name: title);
      expect(name(a.path), want);
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      final again = make();
      again.budgetOnAnyPlatformForTest = true;
      await again.load();
      await again.settleRenamesForTest();
      expect(again.folderRenamesForTest, isEmpty);
      expect(folders(), [want]);
    });

    test('R-12: where no candidate fits the path budget, creation is refused: no fallback name past the room', () async {
      final nb = make();
      nb.budgetOnAnyPlatformForTest = true;
      await nb.load();
      final base = Directory('${root.path}/pad')..createSync(recursive: true);
      nb.settings!.defaultBinderFolder = base.path;
      final cur = nb.defaultBinderFolderPath.length;
      // The room is 257 - the binder file's length - the parent's length: make it 2.
      final want = 255 - binderFileName.length;
      final pad = Directory('${base.path}/${'p' * (want - cur - 1)}')..createSync();
      nb.settings!.defaultBinderFolder = pad.path;
      expect(nb.defaultBinderFolderPath.length, want);
      Directory('${pad.path}/AB').createSync(); // the first two-unit name is taken
      await expectLater(nb.createBinder(name: 'AB'), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('path is too long'))));
      Directory('${pad.path}/Ne').createSync(); // the fallback, cut to the room, is taken too
      await expectLater(nb.createBinder(name: '...'), throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('path is too long'))), reason: 'the empty-title fallback has no room either');
      expect([for (final e in pad.listSync()) if (e is Directory) name(e.path)]..sort(), ['AB', 'Ne']);
    });

    test('S8: an entry kept for a folder that is absent keeps its name out of a new binder', () async {
      final nb = make();
      await nb.load();
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));
      await nb.recoveryStoreForTest!.write(folder: '${binderRoot().path}/New binder', page: stray, baseText: null, time: DateTime.now());
      await nb.recoverNowForTest();
      final a = await nb.createBinder();
      expect(name(a.path), 'New binder 2');
    });

    test('a damaged recovery file does not stop New binder (the limit: it reserves no name)', () async {
      final nb = make();
      await nb.load();
      final dir = Directory(nb.recoveryStoreForTest!.directory.path)..createSync(recursive: true);
      File('${dir.path}/zz-damaged.json').writeAsStringSync('{ not json');
      await nb.recoverNowForTest();
      final a = await nb.createBinder();
      expect(name(a.path), 'New binder');
      expect(a.available, isTrue);
    });

    test('Keeps row: a steward write in progress holds the folder (the rename is due); one started after the request lands at the new folder', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: binders, settings: settings, folderLocks: locks, folderCheckInterval: Duration.zero);
      opened.add(nb);
      final t = await started0(nb);
      final gate = Completer<void>();
      final held = locks.run(Directory(t.a.path), () => gate.future);
      // no-fixed-wait: lets the lock holder take the folder before the write is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final write = nb.setStewardCuration(t.a.path, 'layout', true);
      // no-fixed-wait: lets the write register its hold before the title changes
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(nb.renameBlockerForTest(t.a.path), contains('a steward write'));
      final retitled = nb.updateBinder(t.a.path, title: 'Work'); // needs the folder too
      gate.complete();
      await held;
      await write;
      expect(await retitled, isTrue);
      await until(nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
      // A write that starts after the request waits for the rename and lands at Q.
      expect(await nb.updateBinder(pathOf(nb, t.id), title: 'Other'), isTrue);
      final second = nb.setStewardCuration(pathOf(nb, t.id), 'layout', false);
      await second;
      await until(nb, () => folders().contains('Other'));
      expect(File('${binderRoot().path}/Other/$binderFileName').readAsStringSync(), contains('"layout"'));
      expect(folders(), ['Other']);
    });

    test('S8: a folder that is on disk and unlisted is taken, ignoring case', () async {
      final t = await started();
      Directory('${binderRoot().path}/work').createSync();
      await retitle(t.nb, t.a.path, 'Work');
      expect(folders().toSet(), {'work', 'Work 2'});
    });

    test('R-9: the folder chosen as the default binder folder is not renamed; the setting is not left pointing nowhere', () async {
      final t = await started();
      final p = t.a.path;
      t.nb.settings!.defaultBinderFolder = p;
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'it stays');
      expect(t.nb.settings!.defaultBinderFolder, p);
      expect(t.nb.folderRenameState(p).dueWhy, contains('default folder'));
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work', reason: 'due, not lost');
    });

    test('R-10: the disk check compares sibling names ignoring case, as the reservations do', () async {
      final nb = make();
      await nb.load();
      Directory('${binderRoot().path}/work').createSync(recursive: true);
      expect(await nb.folderNameReserved('${binderRoot().path}/Work'), isTrue);
      expect(await nb.folderNameReserved('${binderRoot().path}/Other'), isFalse);
      expect(await nb.folderNameReserved('${root.path}/no-such-parent/Work'), isFalse);
    });

    test('S8: the .zip open asks the same reservation test, in memory and with the disk', () async {
      final nb = make();
      await nb.load();
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));
      await nb.recoveryStoreForTest!.write(folder: '${binderRoot().path}/Work', page: stray, baseText: null, time: DateTime.now());
      await nb.recoverNowForTest();
      expect(await nb.folderNameReserved('${binderRoot().path}/Work'), isTrue);
      expect(nb.folderNameReservedNow('${binderRoot().path}/Work'), isTrue);
      expect(nb.folderNameReservedNow('${binderRoot().path}/Other'), isFalse);
    });

    test('S4: a stale path is refused after a rename; a new binder at the old folder is written only by a caller that captured it', () async {
      final t = await started();
      final p = t.a.path;
      await retitle(t.nb, p, 'Work');
      final q = pathOf(t.nb, t.id);
      var ran = false;
      await expectLater(t.nb.lockRunForTest(p, () async => ran = true), throwsA(anything));
      expect(ran, isFalse, reason: 'no section at the old folder: refused');
      expect(Directory(p).existsSync(), isFalse, reason: 'the old folder was not re-created');
      // Another binder arrives at the old folder (sync).
      Directory(p).createSync();
      final text = File('$q/$binderFileName').readAsStringSync();
      File('$p/$binderFileName').writeAsStringSync(text.replaceAll(t.id, 'abcdefabcdefabcd'));
      final other = await t.nb.addBinder(p);
      expect(other.binder?.id, 'abcdefabcdefabcd');
      // A writer queued after the new binder was listed captures it at queue time.
      await expectLater(t.nb.lockRunForTest(p, () async => ran = true, expectId: t.id), throwsA(anything), reason: 'the other binder\'s id');
      expect(ran, isFalse);
      await t.nb.lockRunForTest(p, () async => ran = true, expectId: 'abcdefabcdefabcd');
      expect(ran, isTrue, reason: 'a caller that captured the new binder writes');
    });

    test('R-7: a paired lock (a page move) carries the captured binder id through the gate', () async {
      final t = await started();
      final p = t.a.path;
      await retitle(t.nb, p, 'Work');
      final q = pathOf(t.nb, t.id);
      // Another binder arrives at the old folder (sync) and is listed.
      Directory(p).createSync();
      final text = File('$q/$binderFileName').readAsStringSync();
      File('$p/$binderFileName').writeAsStringSync(text.replaceAll(t.id, 'abcdefabcdefabcd'));
      expect((await t.nb.addBinder(p)).binder?.id, 'abcdefabcdefabcd');
      var ran = false;
      await t.nb.underPairForTest(p, q, () async => ran = true);
      expect(ran, isTrue, reason: 'both folders hold the binders captured when the pair was queued');
    });

    test('a blocker found after a taken name clears moving: the record is due and nothing is written as moving', () async {
      final t = await started();
      var calls = 0;
      t.nb.renameMoverForTest = (from, to, {beforeOsCall, alsoMoved = const [], ask, walk}) async {
        calls++;
        // The name is taken, and an entry is kept under the folder meanwhile (S1 blocks the next look).
        final stray = NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Waits', order: 0));
        await t.nb.recoveryStoreForTest!.write(folder: from, page: stray, baseText: null, time: DateTime.now());
        return MoveOutcome.targetExists;
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(calls, 1);
      expect(folders(), ['New binder']);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull, reason: 'nothing moved: no moving');
      await t.nb.flush();
      expect(((saved()['folderRenames'] as Map)[t.id] as Map)['moving'], isNull);
    });

    test('item 6: after a failed step 6 a keep for the binder is written under the old folder, not the new one', () async {
      final t = await started();
      final p = t.a.path;
      File? aside;
      t.nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        final f = File('$path/$binderFileName');
        aside = File('$path/$binderFileName.away')..writeAsBytesSync(f.readAsBytesSync());
        f.deleteSync();
      };
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(aside, isNotNull);
      final page = NotedPage.create(PageMeta.create(id: 'cccccccccccccccc', title: 'Late', order: 0));
      final out = await t.nb.keepClosedForTest(page, NotedPage.create(page.meta), p);
      expect(out.safe, isTrue);
      final entries = t.nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page.id);
      expect(entries.map((e) => name(e.folder)), ['New binder'], reason: 'the listing still names P, so the keep stays under P');
      // The session map is dropped too: once the binder leaves the list, a keep
      // for P is still written under P, not redirected to Q.
      await t.nb.removeBinder(p);
      final page2 = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Later', order: 0));
      final out2 = await t.nb.keepClosedForTest(page2, NotedPage.create(page2.meta), p);
      expect(out2.safe, isTrue);
      final later = t.nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page2.id);
      expect(later.map((e) => name(e.folder)), ['New binder']);
    });

    test('S2: a keep queued for the old folder after the move is written under the new one; the old folder is not re-created', () async {
      final t = await started();
      final p = t.a.path;
      await retitle(t.nb, p, 'Work');
      final q = pathOf(t.nb, t.id);
      final page = NotedPage.create(PageMeta.create(id: 'cccccccccccccccc', title: 'Late', order: 0));
      // A keep through a stale store of the old folder.
      final out = await t.nb.keepClosedForTest(page, NotedPage.create(page.meta), p);
      expect(out.safe, isTrue);
      final entries = t.nb.recoveryStoreForTest!.indexEntries.where((e) => e.pageId == page.id);
      expect(entries.map((e) => name(e.folder)), ['Work']);
      expect(Directory(p).existsSync(), isFalse);
      expect(Directory(q).existsSync(), isTrue);
    });

    // A kill after the move: the list names the old folder and holds `moving`.
    Future<({String id, String p, String q})> killedAfterMove() async {
      final t = await started();
      final p = t.a.path;
      t.nb.binderHook = (point, path) async {
        if (point == 'renamed-moved') throw StateError('killed after the move');
      };
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.dispose();
      opened.remove(t.nb);
      expect(Directory(p).existsSync(), isFalse);
      return (id: t.id, p: p, q: '${binderRoot().path}/Work');
    }

    Future<void> expectS6(Notebook again, String id, String p) async {
      await again.settleRenamesForTest();
      final s = again.binders.where((b) => b.binder?.id == id || name(b.path) == name(p)).toList();
      expect(s, hasLength(1));
      expect(name(s.single.path), name(p), reason: 'the listing stays at the old folder (S6)');
      expect(s.single.available, isFalse);
    }

    test('S5: a kill between the move and the swap is finished at launch, and nothing else is re-pointed', () async {
      final k = await killedAfterMove();
      expect(((saved()['folderRenames'] as Map)[k.id] as Map)['moving'], 'Work');
      final again = make();
      await again.load();
      await until(again, () => again.binders.any((b) => name(b.path) == 'Work' && b.available));
      expect(again.binders.single.available, isTrue);
      expect(name(again.binders.single.path), 'Work');
      expect(saved().containsKey('folderRenames'), isFalse);
      expect((saved()['namedFolders'] as Map)[k.id], 'Work');
    });

    test('S5: a due record without `moving` never re-points: another device renamed the folder (S6)', () async {
      final k = await killedAfterMove();
      final state = jsonDecode(binders.readAsStringSync()) as Map<String, Object?>;
      ((state['folderRenames'] as Map)[k.id] as Map).remove('moving');
      binders.writeAsStringSync(jsonEncode(state));
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
      expect(Directory(k.q).existsSync(), isTrue);
    });

    test('S5: a sibling holding the id under another name is S6, not re-pointed', () async {
      final k = await killedAfterMove();
      Directory(k.q).renameSync('${binderRoot().path}/Mine');
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
    });

    test('S5: two siblings holding the id are not re-pointed', () async {
      final k = await killedAfterMove();
      Directory('${binderRoot().path}/Copy').createSync();
      File('${k.q}/$binderFileName').copySync('${binderRoot().path}/Copy/$binderFileName');
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
    });

    test('S5: an entry kept under the old folder blocks the re-pointing, and stays reachable at it (DR R-7)', () async {
      final t = await started();
      final p = t.a.path;
      final stray = NotedPage.create(PageMeta.create(id: 'dddddddddddddddd', title: 'Waits', order: 0));
      t.nb.binderHook = (point, path) async {
        if (point == 'renamed-moved') {
          // A closed page's keep lands under the old folder, then the process is killed.
          await t.nb.recoveryStoreForTest!.write(folder: p, page: stray, baseText: null, time: DateTime.now());
          throw StateError('killed after the move');
        }
      };
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.dispose();
      opened.remove(t.nb);
      final again = make();
      await again.load();
      await expectS6(again, t.id, p);
      await again.recoverNowForTest();
      expect(again.recoveryStoreForTest!.indexEntries.where((e) => name(e.folder) == name(p)), hasLength(1), reason: 'the entry stays keyed to the folder the list names');
    });

    test('DR R-9: P replaced by another binder during a busy retry: nothing moves, the replacement keeps its name, the rename is due', () async {
      final t = await started();
      var calls = 0;
      t.nb.renameMoverForTest = (from, to, {beforeOsCall, alsoMoved = const [], ask, walk}) async {
        calls++;
        if (calls == 1) {
          // During the busy delay the folder's binder is replaced by another binder.
          final f = File('$from/$binderFileName');
          f.writeAsStringSync(f.readAsStringSync().replaceAll(t.id, 'abcdefabcdefabcd'));
          return MoveOutcome.busy;
        }
        return moveExclusive(from, to, beforeOsCall: beforeOsCall, alsoMoved: alsoMoved, ask: ask, walk: walk);
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(calls, 1, reason: 'the second attempt re-read the source and stopped');
      expect(folders(), ['New binder']);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
    });

    test('DR R-9: P replaced exactly at beforeOsCall: the check refuses, nothing moves', () async {
      final t = await started();
      t.nb.renameBeforeOsCallForTest = (from) {
        final f = File('$from/$binderFileName');
        f.writeAsStringSync(f.readAsStringSync().replaceAll(t.id, 'abcdefabcdefabcd'));
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
    });

    test('R-8: Save as .zip follows the binder it was started for when the folder is renamed while the picker is open', () async {
      final t = await started();
      final p = t.a.path;
      final out = Directory('${root.path}/out')..createSync();
      final target = '${out.path}/Work.zip';
      final old = binderZipSavePicker;
      addTearDown(() => binderZipSavePicker = old);
      binderZipSavePicker = (_) async {
        await retitle(t.nb, p, 'Work'); // the rename finishes while the picker is open
        return target;
      };
      final notice = await saveBinderZip(
        t.nb,
        t.a,
        roots: () => t.nb.exportRefusedFolders,
        writer: ExportWriter(askReplace: (_) async => true, askPutBack: (_, _) async => false),
      );
      expect(folders(), ['Work']);
      expect(notice, 'Saved Work.zip.');
      expect(File(target).existsSync(), isTrue);
    });

    test('R-5: a remote title arriving while a local rename is due replaces it and is flagged: leaving the page renames nothing', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      final x = await nb.createPage(binderPath: a.path);
      await nb.open(x);
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue); // due, a page is open
      await nb.settleRenamesForTest();
      expect(nb.folderRenamesForTest[id]?.to, 'Work');
      final file = File('${a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'Plans';
      file.writeAsStringSync(jsonEncode(json));
      await nb.checkBinderFile(file.path, force: true);
      await until(nb, () => nb.folderRenamesForTest[id]?.to == 'Plans');
      expect(nb.folderRenamesForTest[id]?.to, 'Plans');
      expect(nb.isRemoteDueForTest(id), isTrue);
      await nb.createPage(); // leave the binder's page
      await until(nb, () => false);
      expect(folders(), ['New binder'], reason: 'only the launch request and the command act on a remote title');
    });

    // R-2: a valid entry kept under an absent folder, and a recovery store that
    // can't be listed when a binder is created.
    Future<Notebook> afterFailedListing(bool indexFails) async {
      final first = make();
      await first.load();
      final stray = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Waits', order: 0));
      await first.recoveryStoreForTest!.write(folder: '${binderRoot().path}/New binder', page: stray, baseText: null, time: DateTime.now());
      await first.flush();
      first.dispose();
      opened.remove(first);
      final nb = make();
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p == 'list' || (indexFails && p == 'index')) throw const FileSystemException('recovery is not readable');
      };
      await nb.load();
      return nb;
    }

    test('R-1: a cover edit typed while a rename is stalled is recorded at once: a quit past the wait asks about it', () async {
      final t = await started();
      final asked = <UserQuestion>[];
      t.nb.questioner = (q, title) async {
        asked.add(q);
        return false; // stay
      };
      final reached = Completer<void>();
      final gate = Completer<void>();
      t.nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        reached.complete();
        await gate.future;
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await reached.future;
      final typing = t.nb.updateBinder(t.a.path, description: 'typed while moving'); // waits for the rename
      expect(t.nb.coverPendingFor(t.a.path), hasLength(1), reason: 'recorded before the wait');
      final exit = await t.nb.prepareToExit(limit: const Duration(milliseconds: 200));
      expect(exit, isFalse, reason: 'quit asked about the unsaved cover change and the answer was to stay');
      expect(asked, contains(UserQuestion.leaveCoverUnsaved));
      t.nb.binderHook = null;
      gate.complete();
      expect(await typing, isTrue, reason: 'it lands at the new folder once the rename is done');
      await t.nb.settleRenamesForTest();
      expect(folders(), ['Work']);
      expect(File('${binderRoot().path}/Work/$binderFileName').readAsStringSync(), contains('typed while moving'));
    });

    test('R-10 follow-up: a parent that can not be listed makes creation refuse, and it returns', () async {
      final nb = make();
      await nb.load();
      nb.listFolderForTest = (dir) => Stream<FileSystemEntity>.error(const FileSystemException('not listable'));
      await expectLater(
        nb.createBinder().timeout(const Duration(seconds: 30)),
        throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('no free name'))),
      );
      nb.listFolderForTest = null;
      expect(name((await nb.createBinder()).path), 'New binder', reason: 'nothing was created, and the queue is free');
    });

    test('R-1 follow-up: a cover edit that holds a due rename up does not postpone it: the rename runs once the cover lands', () async {
      final t = await started();
      var edited = false;
      t.nb.binderHook = (point, path) async {
        if (point != 'rename-due-written' || edited) return;
        edited = true;
        // As the cover does: outside the rename job's own zone.
        Zone.root.run(() => unawaited(t.nb.updateBinder(t.a.path, description: 'typed before the turn')));
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      // A poll on the folder alone: a replay pass (`until`) would start the rename itself.
      await realIoUntil(() => folders().contains('Work'), 'the rename once the cover landed', limit: const Duration(seconds: 5));
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(edited, isTrue);
      expect(folders(), ['Work']);
    });

    test('R-2: after a failed first listing, a new binder still keeps clear of the name an entry is kept under', () async {
      final nb = await afterFailedListing(false);
      final a = await nb.createBinder();
      expect(name(a.path), 'New binder 2');
      expect(nb.recoveryStoreForTest!.indexed, isTrue);
    });

    test('R-2: while the recovery store can not be read at all, no binder is created; after it can, the name is not reused', () async {
      final nb = await afterFailedListing(true);
      await expectLater(nb.createBinder(), throwsA(isA<NotebookException>()));
      expect(folders(), isEmpty, reason: 'nothing was created');
      nb.recoveryStoreForTest!.hook = null;
      final a = await nb.createBinder();
      expect(name(a.path), 'New binder 2');
    });

    test('R-4: an unrelated local change does not turn a remote title into a local one', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      // Another device wrote a title; the watcher has not run.
      final file = File('${a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'From elsewhere';
      file.writeAsStringSync(jsonEncode(json));
      expect(await nb.updateBinder(a.path, description: 'A note'), isTrue);
      await nb.settleRenamesForTest();
      await until(nb, () => false);
      expect(folders(), ['New binder'], reason: 'the description edit did not rename for the remote title');
      expect(nb.folderRenamesForTest[id]?.to, 'From elsewhere');
      expect(nb.isRemoteDueForTest(id), isTrue);
    });

    test('R-6: a destination reserved before an attempt is not moved to: the next numbered name is', () async {
      final t = await started();
      t.nb.binderHook = (point, path) async {
        if (point == 'rename-attempt') t.nb.settings!.defaultPageFolder = '${binderRoot().path}/Work';
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(folders(), ['Work 2']);
      expect(Directory('${binderRoot().path}/Work').existsSync(), isFalse);
    });

    test('R-6: a destination reserved exactly at beforeOsCall is not moved to either', () async {
      final t = await started();
      t.nb.renameBeforeOsCallForTest = (from) {
        t.nb.settings!.defaultPageFolder = '${binderRoot().path}/Work';
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['Work 2']);
      expect(Directory('${binderRoot().path}/Work').existsSync(), isFalse);
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
    });

    test('a user rename while the job is pending stops it: nothing is renamed back, the listing says it moved', () async {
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
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      relistFolderOnly(a.path, 'Mine'); // the user renames the folder while the job waits
      gate.complete();
      await held;
      await nb.settleRenamesForTest();
      await nb.checkFolders();
      expect(folders(), ['Mine'], reason: 'the user\'s folder is untouched');
      expect(nb.binders.single.available, isFalse, reason: 'S6: the list still names the old folder');
      expect(id, isNotEmpty);
    });

    test('the command: from the cover it renames a picked folder at once and the folder follows later titles', () async {
      final picked = await Directory('${root.path}/Elsewhere').create();
      final nb = make(pick: picked.path);
      await nb.load();
      final s = (await nb.newBinderInFolder())!;
      await nb.updateBinder(s.path, title: 'Plans');
      expect(nb.folderRenameState(s.path).enabled, isTrue);
      expect(await nb.renameFolderToMatchTitle(s.path), isNull);
      await nb.settleRenamesForTest();
      final here = nb.binders.single.path;
      expect(name(here), 'Plans');
      expect(norm(File(here).parent.path), isNot(contains('app/binders')), reason: 'a picked folder is renamed where it is');
      expect(nb.namedFolderIdsForTest, contains(s.binder!.id));
      expect(nb.folderRenameState(here).enabled, isFalse, reason: 'the folder fits the title now');
      await retitle(nb, here, 'Other');
      expect(name(nb.binders.single.path), 'Other', reason: 'it follows from now on');
    });

    test('the command: with a page of the binder open it is due, shows why, and runs after leaving', () async {
      final picked = await Directory('${root.path}/Elsewhere2').create();
      final nb = make(pick: picked.path);
      await nb.load();
      final s = (await nb.newBinderInFolder())!;
      final x = await nb.createPage(binderPath: s.path);
      await nb.updateBinder(s.path, title: 'Plans');
      await nb.open(x);
      final note = await nb.renameFolderToMatchTitle(s.path);
      expect(note, "The folder is renamed when you leave this binder's pages.");
      expect(name(nb.binders.single.path), isNot('Plans'));
      final st = nb.folderRenameState(nb.binders.single.path);
      expect(st.dueTo, 'Plans');
      expect(st.dueWhy, 'Close the pages of this binder first.');
      await nb.createPage(); // leaves the binder's pages
      await until(nb, () => name(nb.binders.single.path) == 'Plans');
      expect(name(nb.binders.single.path), 'Plans');
    });

    test('the command acts on a due record that arrived from a file change, at once', () async {
      final t = await started();
      final file = File('${t.a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'From elsewhere';
      file.writeAsStringSync(jsonEncode(json));
      await t.nb.checkBinderFile(file.path, force: true);
      await until(t.nb, () => t.nb.isRemoteDueForTest(t.id));
      expect(folders(), ['New binder']);
      expect(await t.nb.renameFolderToMatchTitle(pathOf(t.nb, t.id)), isNull);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['From elsewhere']);
    });

    test('the command again while the job is pending is a no-op', () async {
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
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      expect(await nb.renameFolderToMatchTitle(a.path), isNull, reason: 'pending: nothing to do');
      gate.complete();
      await held;
      await nb.settleRenamesForTest();
      expect(folders(), ['Work']);
    });

    // The rows below finish the note's tables: S5's conditions, the crash table,
    // the action table, the findings and the reviewers'.

    test('S5: a folder that was not there at launch is finished by the next folder check', () async {
      final k = await killedAfterMove();
      Directory(k.q).renameSync('${binderRoot().path}/Work.tmp');
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
      Directory('${binderRoot().path}/Work.tmp').renameSync(k.q);
      await again.checkFolders();
      await until(again, () => again.binders.any((b) => name(b.path) == 'Work' && b.available));
      expect(name(again.binders.single.path), 'Work');
      expect(saved().containsKey('folderRenames'), isFalse);
    });

    test('S5: a dataless binder file in the parent makes it S6', () async {
      final k = await killedAfterMove();
      final stub = Directory('${binderRoot().path}/Stub')..createSync();
      File('${stub.path}/${stubNameOf(binderFileName)}').writeAsStringSync('');
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
      expect(Directory(k.q).existsSync(), isTrue);
    });

    test('S5: more folders in the parent than the enumeration cap makes it S6', () async {
      final k = await killedAfterMove();
      Directory('${binderRoot().path}/Other').createSync();
      final again = make();
      again.setDiscoveryLimitsForTest(folders: 1);
      await again.load();
      await expectS6(again, k.id, k.p);
    });

    // Each condition of S5 about the old folder has a test of its own: the
    // listing state (`missing`, `_hold`) and the disk (a binder file, a page file,
    // their asides, which a section that has not looked again does not know).
    test('S5: an old folder that exists again, empty, is not re-pointed away from (the listing is not missing)', () async {
      final k = await killedAfterMove();
      Directory(k.p).createSync();
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      await again.checkFolders();
      await again.settleRenamesForTest();
      expect(again.binders.where((b) => name(b.path) == 'Work'), isEmpty, reason: 'nothing was re-pointed');
      expect(Directory(k.q).existsSync(), isTrue);
    });

    test('S5: a listing held for another binder is never re-pointed, also after the folder is gone again', () async {
      final k = await killedAfterMove();
      Directory(k.p).createSync();
      final text = File('${k.q}/$binderFileName').readAsStringSync();
      File('${k.p}/$binderFileName').writeAsStringSync(text.replaceAll(k.id, 'abcdefabcdefabcd'));
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      expect(again.binders.single.hold, isNotNull, reason: 'held: another binder is in the folder');
      Directory(k.p).deleteSync(recursive: true);
      await again.checkFolders(); // the folder is gone; the listing is missing and keeps its hold
      await again.settleRenamesForTest();
      expect(again.binders.single.missing, isTrue);
      expect(again.binders.single.hold, isNotNull, reason: 'the hold outlives the folder until the listing is read again');
      expect(Directory(k.q).existsSync(), isTrue);
      expect(again.binders.where((b) => name(b.path) == 'Work'), isEmpty, reason: 'nothing was re-pointed');
    });

    // The listing says "missing" (it has not looked again); the disk has changed.
    Future<({Notebook again, ({String id, String p, String q}) k})> staleListing() async {
      final k = await killedAfterMove();
      Directory(k.q).renameSync('${binderRoot().path}/Work.tmp');
      final again = make();
      await again.load();
      await expectS6(again, k.id, k.p);
      return (again: again, k: k);
    }

    Future<void> staysS6(Notebook again, ({String id, String p, String q}) k) async {
      Directory('${binderRoot().path}/Work.tmp').renameSync(k.q); // the folder to re-point to is now named right
      await again.finishInterruptedForTest();
      await again.settleRenamesForTest();
      expect(Directory(k.q).existsSync(), isTrue);
      expect(again.binders.where((b) => name(b.path) == 'Work'), isEmpty, reason: 'nothing was re-pointed');
    }

    test('S5: a binder file that came back in the old folder is not re-pointed away from', () async {
      final s = await staleListing();
      Directory(s.k.p).createSync();
      File('${binderRoot().path}/Work.tmp/$binderFileName').copySync('${s.k.p}/$binderFileName');
      await staysS6(s.again, s.k);
    });

    test('S5: a page file that is left in the old folder is not re-pointed away from', () async {
      final s = await staleListing();
      Directory(s.k.p).createSync();
      File('${s.k.p}/left.canvas').writeAsStringSync('x');
      await staysS6(s.again, s.k);
      expect(File('${s.k.p}/left.canvas').existsSync(), isTrue);
    });

    for (final suffix in ['.1234-abcd1234-abcd1234.cas-old', '.1234-abcd1234-abcd1234.cas-verified']) {
      test('S5: the aside of a page file ($suffix) left in the old folder counts as a page file', () async {
        final s = await staleListing();
        Directory(s.k.p).createSync();
        File('${s.k.p}/page.canvas$suffix').writeAsStringSync('x');
        await staysS6(s.again, s.k);
      });
    }

    test('S5: the aside of the binder file left in the old folder counts as the binder file', () async {
      final s = await staleListing();
      Directory(s.k.p).createSync();
      File('${s.k.p}/$binderFileName.1234-abcd1234-abcd1234.cas-old').writeAsStringSync('x');
      await staysS6(s.again, s.k);
    });

    test('0190: a dataless binder file at the folder is never read by the rename: nothing moves', () async {
      final t = await started();
      final file = '${t.a.path}/$binderFileName';
      addTearDown(() => debugDatalessPaths = null);
      t.nb.binderHook = (point, path) async {
        if (point == 'rename-attempt') debugMarkDataless(file); // the binder file is not downloaded now
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(folders(), ['New binder'], reason: 'a file that is not downloaded is not read, so the source is not known to be the binder');
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
    });

    test('S5: Remove binder and quit during an S5 finish complete', () async {
      final k = await killedAfterMove();
      final parked = Completer<void>();
      final release = Completer<void>();
      final again = make();
      again.binderHook = (point, path) async {
        if (point == 'parsed' && name(path) == 'Work') {
          if (!parked.isCompleted) parked.complete();
          await release.future;
        }
      };
      await again.load();
      await parked.future; // the finish is in its swap
      expect(again.renameIdleForTest, isFalse, reason: 'a rename (the finish) is running');
      final removal = again.removeBinder(k.p);
      final exit = again.prepareToExit();
      release.complete();
      await removal.timeout(const Duration(seconds: 20));
      expect(await exit.timeout(const Duration(seconds: 20)), isTrue);
      again.binderHook = null;
      expect(again.binders, isEmpty);
      expect(again.renameIdleForTest, isTrue);
    });


    test('crash row: P vanishes before the lock turn: the gate fails, the rename stays due with no moving, S6 follows', () async {
      final t = await started();
      final p = t.a.path;
      t.nb.binderHook = (point, path) async {
        if (point == 'rename-due-written') Directory(p).deleteSync(recursive: true);
      };
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(folders(), isEmpty);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      expect(t.nb.folderRenamesForTest[t.id]?.moving, isNull);
      expect(((saved()['folderRenames'] as Map?)?[t.id] as Map?)?['moving'], isNull);
      await t.nb.checkFolders();
      expect(t.nb.binders.single.available, isFalse);
    });

    test('test 20 and the Q-vanishes row: the step-6 open fails, the list is not written, claim and renaming are cleared, S5 finishes at the next check', () async {
      final t = await started();
      final p = t.a.path;
      File? aside;
      t.nb.binderHook = (point, path) async {
        if (point != 'renamed-moved') return;
        final f = File('$path/$binderFileName');
        aside = File('$path/$binderFileName.away')..writeAsBytesSync(f.readAsBytesSync());
        f.deleteSync();
      };
      expect(await t.nb.updateBinder(p, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect((saved()['binders'] as List).map((e) => name(e as String)), ['New binder'], reason: 'the list is not written');
      expect(((saved()['folderRenames'] as Map)[t.id] as Map)['moving'], 'Work');
      expect(t.nb.renameBlockerForTest(p), isNot(contains('renam')), reason: 'renaming is cleared');
      final q = '${binderRoot().path}/Work';
      File('$q/$binderFileName').writeAsBytesSync(aside!.readAsBytesSync());
      aside!.deleteSync();
      await t.nb.checkFolders();
      await until(t.nb, () => t.nb.binders.any((b) => name(b.path) == 'Work' && b.available));
      await t.nb.flush();
      expect((saved()['binders'] as List).map((e) => name(e as String)), ['Work']);
      expect(saved().containsKey('folderRenames'), isFalse);
      expect(name((await t.nb.createBinder()).path), 'New binder 2', reason: 'no claim left behind');
    });

    test('action row: the title changed again while the job is pending lands after it, and the folder follows', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: binders, settings: settings, folderLocks: locks, folderCheckInterval: Duration.zero);
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      final second = nb.updateBinder(a.path, title: 'Other');
      gate.complete();
      await held;
      expect(await second, isTrue);
      await nb.settleRenamesForTest(); // only the rename queue: nothing else asks for a look
      expect(folders(), ['Other']);
      expect(nb.folderRenamesForTest, isEmpty);
    });

    test('action row: the title changed again while the rename is due moves the record', () async {
      final t = await started();
      await t.nb.open(t.x);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      expect(await t.nb.updateBinder(t.a.path, title: 'Other'), isTrue);
      expect(t.nb.folderRenamesForTest[t.id]?.to, 'Other', reason: 'the record follows the new title');
      await t.nb.createPage(); // leaves the binder's pages
      await until(t.nb, () => folders().contains('Other'));
      expect(folders(), ['Other']);
    });

    test('action row: Exit while the job is pending waits for it, and the list is written once with the new folder', () async {
      final locks = FolderLocks();
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: binders, settings: settings, folderLocks: locks, folderCheckInterval: Duration.zero);
      opened.add(nb);
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage();
      await nb.flush();
      final gate = Completer<void>();
      final held = locks.run(binderRoot(), () => gate.future);
      // no-fixed-wait: lets the lock holder take the lock before the rename is queued
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await nb.updateBinder(a.path, title: 'Work'), isTrue);
      final exit = nb.prepareToExit();
      gate.complete();
      await held;
      expect(await exit, isTrue);
      expect(folders(), ['Work']);
      expect((saved()['binders'] as List).map((e) => name(e as String)), ['Work']);
      expect(saved().containsKey('folderRenames'), isFalse);
    });

    test('action row: a P re-created by sync after the swap is reported once at a folder check and left alone', () async {
      final notices = <String>[];
      final t = await started();
      final sub = t.nb.attachmentNotices.listen(notices.add);
      addTearDown(sub.cancel);
      final p = t.a.path;
      await retitle(t.nb, p, 'Work');
      expect(notices.where((n) => n.startsWith('Some files stayed')), isEmpty);
      Directory(p).createSync();
      File('$p/Inbox.md').writeAsStringSync('late line');
      await t.nb.checkFolders();
      await t.nb.checkFolders();
      await Future<void>.delayed(Duration.zero);
      expect(notices.where((n) => n.startsWith('Some files stayed in the old folder')), hasLength(1));
      expect(File('$p/Inbox.md').readAsStringSync(), 'late line');
      expect(folders(), ['New binder', 'Work']);
    });

    test('R2-R-4: an offline standalone folder called Work keeps the name from a binder retitled Work', () async {
      binders.parent.createSync(recursive: true);
      binders.writeAsStringSync(jsonEncode({'format': 1, 'binders': <String>[], 'standaloneFolders': ['${binderRoot().path}/Work']}));
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      await nb.createPage();
      await nb.flush();
      await retitle(nb, a.path, 'Work');
      expect(folders(), ['Work 2']);
    });

    test('R2-R-5: a New subpage made while the swap is under way lands in the binder at its new folder', () async {
      final t = await started();
      final parked = Completer<void>();
      final release = Completer<void>();
      t.nb.binderHook = (point, path) async {
        if (point == 'parsed' && name(path) == 'Work') {
          parked.complete();
          await release.future;
        }
      };
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await parked.future;
      final sub = t.nb.createPage(parentId: t.x);
      release.complete();
      final id = await sub;
      await t.nb.settleRenamesForTest();
      t.nb.binderHook = null;
      expect(File('${binderRoot().path}/Work/$id.canvas').existsSync(), isTrue, reason: 'in X at Q');
      expect(folders(), ['Work']);
      expect(t.nb.pageTitleOf(id), isNotNull);
      expect(pathOf(t.nb, t.id), endsWith('Work'));
    });

    test('R2-R-5: a parent whose location is not known refuses the new page', () async {
      final nb = make();
      await nb.load();
      await expectLater(nb.createPage(parentId: 'ffffffffffffffff'), throwsA(isA<NotebookException>()));
    });

    test('R2-R-6: a save-as-template paused at saveAssets keeps the folder in place; the rename runs after it', () async {
      final nb = make();
      final t = await started0(nb);
      final gate = Completer<void>();
      final reached = Completer<void>();
      nb.templateStepHook = (step) async {
        if (step == 'saveAssets') {
          if (!reached.isCompleted) reached.complete();
          await gate.future;
        }
      };
      final saving = nb.saveBinderAsTemplate(t.a.path, name: 'T');
      await reached.future;
      expect(await nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      expect(folders(), ['New binder'], reason: 'the folder stays while the template reads it');
      expect(nb.folderRenamesForTest[t.id]?.to, 'Work');
      gate.complete();
      await saving;
      await until(nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
    });

    test('R2-R-9: a folder given Work and renamed by hand to a default-looking name is theirs after a restart', () async {
      final nb = make();
      await nb.load();
      final a = await nb.createBinder();
      final id = a.binder!.id;
      await retitle(nb, a.path, 'Work');
      await nb.flush();
      nb.dispose();
      opened.remove(nb);
      relist('${binderRoot().path}/Work', 'New binder 7');
      final again = make();
      await again.load();
      await again.settleRenamesForTest();
      await retitle(again, pathOf(again, id), 'Other');
      expect(folders(), ['New binder 7'], reason: 'not renamed');
      expect(again.namedFolderIdsForTest, isNot(contains(id)));
    });

    test('reviewer 4: a sync-arrived title is not renamed by a hold release; the command renames at once', () async {
      final t = await started();
      final file = File('${t.a.path}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json['title'] = 'From elsewhere';
      file.writeAsStringSync(jsonEncode(json));
      await t.nb.checkBinderFile(file.path, force: true);
      await until(t.nb, () => t.nb.isRemoteDueForTest(t.id));
      final gate = Completer<void>();
      final job = t.nb.holdBinderForZip(t.a.path, () => gate.future);
      gate.complete();
      await job; // a hold release asks for the rename
      await until(t.nb, () => false);
      expect(folders(), ['New binder'], reason: 'a hold release does not act on a remote record');
      expect(await t.nb.renameFolderToMatchTitle(pathOf(t.nb, t.id)), isNull);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['From elsewhere']);
    });

    test('reviewer 5: an owed put-back with a page in the binder blocks the rename, which runs after the put-back', () async {
      final nb = make();
      final t = await started0(nb);
      final assets = Directory('${t.a.path}/${assetsFolderName(t.x)}')..createSync(recursive: true);
      File('${assets.path}/${attachmentFileName(contentHash(const [1, 2, 3]), 'bin')}').writeAsBytesSync(const [1, 2, 3]);
      Notebook.forceCopyMoveForTest = true;
      final deleted = await nb.delete(t.x);
      Notebook.forceCopyMoveForTest = false;
      registerCoordinator(root.path, _Refuser((w) => w.intents.any((i) => i.kind == CoordinationKind.move && i.path.contains('.deleted-'))));
      addTearDown(() => unregisterCoordinator(root.path));
      try {
        await nb.undoDelete(deleted);
      } on Object {
        // the put-back is refused; the page may come back
      }
      expect(nb.renameBlockerForTest(t.a.path), contains('Attachments of deleted pages'));
      expect(await nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      unregisterCoordinator(root.path);
      await nb.checkFolders();
      await until(nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
    });

    test('reviewer 8: a closed page pinned to a chosen file keeps that file, and the steward view and tracker state follow', () async {
      final t = await started();
      final original = readPage(File('${t.a.path}/${t.x}.canvas').readAsStringSync());
      final alt = File('${t.a.path}/alternate.canvas');
      final box = BoxRecord.create(id: 'fromalt', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'alt', rev: 'r-alt');
      alt.writeAsStringSync(writePage(NotedPage.fromParts(original.top, original.meta, [...original.nodes, box])));
      await t.nb.adoptUnlistedPageFile(alt.path, t.x);
      expect(name(t.nb.chosenFileForTest(t.x).path!), 'alternate.canvas');
      await t.nb.stewardView(t.a.path, settle: false);
      expect(t.nb.stewardViewOf(t.a.path), isNotNull);
      t.nb.seedTrackerStateForTest(t.a.path, 3);
      final p = t.a.path;
      await retitle(t.nb, p, 'Work');
      final q = pathOf(t.nb, t.id);
      expect(name(q), 'Work');
      expect(norm(t.nb.chosenFileForTest(t.x).path!), '${norm(q)}/alternate.canvas', reason: 'the chosen file is chosen again at Q');
      expect(t.nb.stewardViewOf(q), isNotNull, reason: 'the steward view follows');
      expect(t.nb.stewardViewOf(p), isNull);
      expect(t.nb.trackerPendingCount(q), 3, reason: 'the tracker state follows');
      expect(t.nb.trackerPendingCount(p), 0);
      await t.nb.open(t.x);
      expect(t.nb.current!.page.node('fromalt'), isNotNull, reason: 'shown from the chosen file');
    });

    test('R1-R-8 kept: a conflict copy in the folder is merged after a local rename', () async {
      final t = await started();
      final p = t.a.path;
      final original = readPage(File('$p/${t.x}.canvas').readAsStringSync());
      final box = BoxRecord.create(id: 'fromcopy', typeId: 'test.other', dataVersion: 1, bounds: const Bounds(300, 300, 100, 40), data: RawJson.encode({'n': 1}), snapshotText: 'copy', rev: 'r-copy');
      File('$p/${t.x}-DESKTOP-4QK2N8L.canvas').writeAsStringSync(writePage(NotedPage.fromParts(original.top, original.meta, [...original.nodes, box])));
      await retitle(t.nb, p, 'Work');
      final q = pathOf(t.nb, t.id);
      await until(t.nb, () => !File('$q/${t.x}-DESKTOP-4QK2N8L.canvas').existsSync());
      expect(File('$q/${t.x}-DESKTOP-4QK2N8L.canvas').existsSync(), isFalse, reason: 'merged at once');
      expect(readPage(File('$q/${t.x}.canvas').readAsStringSync()).node('fromcopy'), isNotNull);
    });

    test('a file held open in the folder fails the move on Windows: the rename stays due and runs once it is closed', () async {
      final t = await started();
      final held = File('${t.a.path}/${t.x}.canvas').openSync();
      try {
        expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
        await t.nb.settleRenamesForTest();
        expect(folders(), ['New binder']);
        expect(t.nb.folderRenamesForTest[t.id]?.to, 'Work');
      } finally {
        held.closeSync();
      }
      await t.nb.createPage();
      await until(t.nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
    }, skip: !Platform.isWindows);

    test('a held delete (the Deleted bar is open) blocks the rename until it is closed', () async {
      final t = await started();
      final deleted = await t.nb.delete(t.x);
      expect(t.nb.renameBlockerForTest(t.a.path), isNotNull);
      expect(await t.nb.updateBinder(t.a.path, title: 'Work'), isTrue);
      await t.nb.settleRenamesForTest();
      expect(folders(), ['New binder']);
      await t.nb.undoDelete(deleted);
      await until(t.nb, () => folders().contains('Work'));
      expect(folders(), ['Work']);
    });

    test('the command is disabled in a pull-only location, with its reason', () async {
      final ro = await Directory('${root.path}/RO').create();
      final dir = await Directory('${ro.path}/Plans').create();
      final first = make();
      await first.load();
      final s = await first.addBinder(dir.path);
      await first.updateBinder(s.path, title: 'Other');
      await first.flush();
      first.dispose();
      opened.remove(first);
      final settings = AppSettings(settingsFile);
      openedSettings.add(settings);
      final nb = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero, bindersFile: binders, settings: settings, readOnlyRoots: [ro.path], folderCheckInterval: Duration.zero);
      opened.add(nb);
      await nb.load();
      final st = nb.folderRenameState(nb.binders.single.path);
      expect(st.enabled, isFalse);
      expect(st.why, isNotEmpty);
      expect(Directory(dir.path).existsSync(), isTrue);
    });
  });
}

// Binder "New binder" with a page that is not open, over [nb].
Future<({Notebook nb, BinderSection a, String id, String x})> started0(Notebook nb) async {
  await nb.load();
  final a = await nb.createBinder();
  final x = await nb.createPage(binderPath: a.path);
  await nb.createPage();
  await nb.flush();
  return (nb: nb, a: a, id: a.binder!.id, x: x);
}

// A coordinator that refuses what [refuse] says (a busy move).
class _Refuser implements StorageCoordinator {
  _Refuser(this.refuse);

  bool Function(CoordinatedWrite write) refuse;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    if (refuse(write)) throw StorageBusy(StorageBusyReason.coordination, const []);
    return body();
  }
}

// The folder of the binder at [path] is renamed to [to] on disk only, as a user can in the file manager.
void relistFolderOnly(String path, String to) {
  final dir = Directory(path);
  dir.renameSync('${dir.parent.path}/$to');
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
