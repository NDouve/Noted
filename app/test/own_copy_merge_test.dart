// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An open page shown from its own conflict-copy-named file (it was opened
// while `<id>.canvas` was away) when the original comes back: a save never
// merges inside its own job, and the merge runs from outside the chain (t8,
// design 2026-11-26-01 revision 4.1).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugMarkDataless, debugUnmarkDataless, debugDatalessPaths;

import 'support/armed_module.dart';
import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart' show realIoScale, realIoUntil;
import 'support/marked_file.dart';
import 'support/raw_fields.dart';
import 'support/trouble_world.dart' show until;

Map<String, Object?> doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

// A store whose replaces of the page's own file fail while [fail] is set.
class FailingStore extends PageStore {
  FailingStore(super.directory);

  bool fail = false;

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    if (fail) {
      throw FileSystemException(
        'write failed',
        pathFor(page.id),
        const OSError('Access is denied', 5),
      );
    }
    return super.saveIfUnchanged(
      page,
      expectedText,
      onPublishStamp: onPublishStamp,
      expect: expect,
    );
  }
}

/// Runs every coordinated call's body at once.
class _PassThrough implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) =>
      body();
}

void main() {
  const id = 'p1';
  final within = const Duration(seconds: 5) * realIoScale;
  final sep = Platform.pathSeparator;
  late Directory dir;
  late Directory recDir;
  late ModuleRegistry modules;
  late Notebook nb;
  late PageStore st;
  late BoxRecord baseBox;

  String originalPath() => '${dir.path}$sep$id.canvas';
  String copyPath() => '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas';

  BoxRecord noteBox(String text, {Bounds at = const Bounds(10, 10, 200, 40)}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(createBox(codec, at), codec, codec.decode(doc(text), 1));
  }

  NotedPage read(String path) => readPage(File(path).readAsStringSync());

  Set<String> ids(NotedPage p) => p.nodes.map((n) => n.id).toSet();

  Notebook make(
    PageStore store, {
    Duration leaveSaveLimit = const Duration(seconds: 5),
  }) => Notebook(
    store,
    modules,
    saveDelay: const Duration(hours: 1),
    recoveryDirectory: recDir,
    copyRetireAfter: const Duration(hours: 1),
    leaveSaveLimit: leaveSaveLimit,
  );

  // The page exists only as its copy-named file, and is open from it.
  Future<void> start({
    bool armed = false,
    PageStore Function(Directory)? store,
    Duration leaveSaveLimit = const Duration(seconds: 5),
  }) async {
    dir = await Directory.systemTemp.createTemp('noted_own_copy');
    recDir = Directory('${dir.path}-rec');
    modules = buildModules();
    if (armed) modules.register(ArmedModule(modules.moduleFor('noted.note')!));
    baseBox = noteBox('base');
    final page = NotedPage.create(
      PageMeta.create(id: id, title: 'Page', order: 0),
    ).insertNode(baseBox);
    File(copyPath()).writeAsStringSync(writePage(page));
    st = (store ?? PageStore.new)(dir);
    nb = make(st, leaveSaveLimit: leaveSaveLimit);
    await nb.load();
    if (nb.currentId != id) await nb.open(id);
    expect(nb.pageFileForTest(id), copyPath());
  }

  tearDown(() async {
    ArmedCodec.armed = false;
    nb.dispose();
    await deleteTestFolder(dir);
    if (recDir.existsSync()) {
      await busyRetry(() => recDir.delete(recursive: true));
    }
  });

  // The original comes back holding box A, which only it has.
  BoxRecord originalArrives() {
    final a = noteBox(
      'only in the original',
      at: const Bounds(400, 10, 200, 40),
    );
    File(originalPath())
        .writeAsStringSync(writePage(read(copyPath()).insertNode(a)));
    return a;
  }

  // Edit E is typed on the open page.
  BoxRecord type(String text, {Bounds at = const Bounds(10, 300, 0, 0)}) {
    final c = nb.current!;
    final e = c.createBoxAt(at);
    c.commit(e.id, modules.codecs.codecFor('noted.note')!.decode(doc(text), 1));
    return c.page.node(e.id)! as BoxRecord;
  }

  Future<List<String>> entries() async => [
    for (final e in (await nb.recoveryStoreForTest!.list()).entries) e.page.id,
  ];

  // The merge has landed: A and [also] on screen and in the original, which
  // is the page's file, and the copy is gone after a recovery keep.
  Future<void> expectMerged(
    BoxRecord a, [
    List<BoxRecord> also = const [],
  ]) async {
    final want = {baseBox.id, a.id, for (final b in also) b.id};
    expect(ids(nb.current!.page), containsAll(want));
    await nb.flush();
    expect(ids(read(originalPath())), containsAll(want));
    expect(nb.pageFileForTest(id), originalPath());
    expect(File(copyPath()).existsSync(), isFalse);
    expect(
      await entries(),
      contains(id),
      reason: 'the copy was kept in recovery first',
    );
    expect(nb.unreadable, isEmpty);
    expect(nb.trouble.isTrouble, isFalse);
  }

  // Nothing merged: the page still saves to the copy, which holds it.
  void expectNotMerged(BoxRecord a) {
    expect(nb.pageFileForTest(id), copyPath());
    expect(File(copyPath()).existsSync(), isTrue);
    expect(nb.current!.page.node(a.id), isNull);
  }

  group('the live case', () {
    test('a save lands on the copy within 5 s, and the merge lands after it from outside the job', () async {
      await start();
      final a = originalArrives();
      final originalText = File(originalPath()).readAsStringSync();
      final e = type('E');
      final r = await nb.saveOpenPageForTest().timeout(within);
      expect(r.end, SaveEnd.landed);
      final copyText = File(copyPath()).readAsStringSync();
      expect(
        readPage(copyText).node(e.id),
        isNotNull,
        reason: 'the save wrote the file it opened from',
      );
      expect(nb.knownTextForTest(copyPath()), copyText);
      expect(nb.checkQueueIdleForTest, isTrue);
      expect(nb.unreadable, isEmpty);
      expect(
        File(originalPath()).readAsStringSync(),
        originalText,
        reason: 'nothing merged inside the save',
      );
      expectNotMerged(a);

      await nb.checkFile(originalPath()).timeout(within);
      await expectMerged(a, [e]);
    });

    test('the copy\'s own event merges the original (the self-merge regression: A appears)', () async {
      await start();
      final a = originalArrives();
      final e = type('E');
      await nb.checkFile(copyPath()).timeout(within);
      await expectMerged(a, [e]);
    });

    test('the folder tick merges the original', () async {
      await start();
      final a = originalArrives();
      final e = type('E');
      await nb.folderTickForTest().timeout(within);
      await expectMerged(a, [e]);
    });
  });

  test('B1: the screen\'s geometry and header win over the original at equal revisions', () async {
    await start();
    final a = originalArrives();
    final c = nb.current!;
    const moved = Bounds(50, 500, 200, 40);
    c.requestBounds(baseBox.id, moved);
    c.updateMeta(c.page.meta.withTitle('Renamed'));
    await nb.checkFile(copyPath()).timeout(within);
    await expectMerged(a);
    expect((c.page.node(baseBox.id)! as BoxRecord).bounds, moved);
    expect(c.page.meta.title, 'Renamed');
    final disk = read(originalPath());
    expect((disk.node(baseBox.id)! as BoxRecord).bounds, moved);
    expect(disk.meta.title, 'Renamed');
  });

  test('B2: the original listed first (save trouble), then the next save lands with _known intact and the merge lands later', () async {
    late FailingStore failing;
    await start(store: (d) => failing = FailingStore(d));
    final e = type('E');
    failing.fail = true;
    final failed = await nb.saveOpenPageForTest().timeout(within);
    expect(failed.end, isNot(SaveEnd.landed));
    expect(nb.trouble.isTrouble, isTrue);
    final a = originalArrives();
    // The original's check: the merge can't run now, so it is listed as before.
    await nb.checkFile(originalPath()).timeout(within);
    expect(nb.unreadable.map((u) => u.path), contains(originalPath()));
    expectNotMerged(a);
    failing.fail = false;
    final r = await nb.saveOpenPageForTest().timeout(within);
    expect(
      r.end,
      SaveEnd.landed,
      reason: 'the save meets its own file, not a duplicate',
    );
    final copyText = File(copyPath()).readAsStringSync();
    expect(readPage(copyText).node(e.id), isNotNull);
    expect(nb.knownTextForTest(copyPath()), copyText);
    expect(nb.trouble.isTrouble, isFalse);
    await nb.folderTickForTest().timeout(within);
    await expectMerged(a, [e]);
  });

  test('B3: a failure after the publish and before the re-point changes nothing of the page\'s file, and loses nothing', () async {
    await start();
    final a = originalArrives();
    final e = type('E');
    await nb.flush();
    final copyText = File(copyPath()).readAsStringSync();
    nb.syncHook = (point, _) async {
      if (point == 'own-copy-published') {
        throw const FileSystemException('injected');
      }
    };
    await nb.checkFile(copyPath()).timeout(within);
    expect(nb.pageFileForTest(id), copyPath());
    expect(st.pathFor(id), copyPath(), reason: 'PageStore._paths is unchanged');
    expect(nb.knownTextForTest(copyPath()), copyText);
    expect(nb.knownTextForTest(originalPath()), isNull);
    expect(File(copyPath()).readAsStringSync(), copyText);
    expect(
      ids(read(originalPath())),
      containsAll({baseBox.id, a.id, e.id}),
      reason: 'the publish landed',
    );
    expect(nb.current!.page.node(a.id), isNull);
    nb.syncHook = null;
    await nb.folderTickForTest().timeout(within);
    await expectMerged(a, [e]);
  });

  test('Codex R-1: an original that holds another page by then is neither written, deleted nor adopted, also after a restart', () async {
    await start();
    originalArrives();
    final e = type('E');
    await nb.flush();
    final copyText = File(copyPath()).readAsStringSync();
    final other = NotedPage.create(
      PageMeta.create(id: 'other', title: 'Other', order: 1),
    ).insertNode(noteBox('other'));
    nb.syncHook = (point, path) async {
      if (point == 'own-copy-original') {
        File(path).writeAsStringSync(writePage(other));
      }
    };
    final screen = writePage(nb.current!.page);
    await nb.checkFile(copyPath()).timeout(within);
    nb.syncHook = null;
    expect(File(originalPath()).readAsStringSync(), writePage(other));
    expect(File(copyPath()).readAsStringSync(), copyText);
    expect(nb.pageFileForTest(id), copyPath());
    expect(writePage(nb.current!.page), screen);
    expect(await entries(), isEmpty);
    // After a restart both are pages of their own, and the copy still holds this one.
    nb.dispose();
    nb = make(PageStore(dir));
    await nb.load();
    expect(nb.tree[id], isNotNull);
    expect(nb.tree['other'], isNotNull);
    expect(nb.pageFileForTest(id), copyPath());
    expect(read(copyPath()).node(e.id), isNotNull);
  });

  test(
    'N4: a Discard between the snapshot and the publish publishes nothing',
    () async {
      await start();
      final a = originalArrives();
      type('E');
      final originalText = File(originalPath()).readAsStringSync();
      nb.syncHook = (point, _) async {
        if (point == 'own-copy-merged') nb.raiseFloorForTest();
      };
      await nb.checkFile(copyPath()).timeout(within);
      nb.syncHook = null;
      expect(File(originalPath()).readAsStringSync(), originalText);
      expectNotMerged(a);
    },
  );

  test('a failure after the re-point: the original stays the page\'s file, is not listed, the next save lands and the copy retires', () async {
    await start();
    final a = originalArrives();
    final e = type('E');
    nb.ownCopyRepointHookForTest = (_) =>
        throw StateError('injected after the re-point');
    await nb.checkFile(copyPath()).timeout(within); // 3a
    nb.ownCopyRepointHookForTest = null;
    expect(nb.pageFileForTest(id), originalPath());
    expect(
      nb.unreadable.map((u) => u.path),
      isNot(contains(originalPath())),
      reason: 'never a duplicate of the page',
    );
    final r = await nb.saveOpenPageForTest().timeout(within);
    expect(r.end, SaveEnd.landed);
    final disk = read(originalPath());
    expect(
      ids(disk),
      containsAll({baseBox.id, a.id, e.id}),
      reason: 'the save merged the original first',
    );
    expect(ids(nb.current!.page), containsAll({baseBox.id, a.id, e.id}));
    expect(nb.trouble.isTrouble, isFalse);
    // The copy, not retired, is an ordinary copy of the page now: its next
    // check merges it (it adds nothing) and retires it.
    await nb.checkFile(copyPath()).timeout(within);
    expect(File(copyPath()).existsSync(), isFalse);
    expect(nb.unreadable, isEmpty);
  });

  test('a draft that collides with the original\'s version of its box is saved with it, both kept', () async {
    await start();
    final codec = modules.codecs.codecFor('noted.note')!;
    final theirs = commitBox(baseBox, codec, codec.decode(doc('theirs'), 1), device: 'other');
    File(originalPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(theirs)));
    final c = nb.current!;
    var commits = 0;
    void commit() {
      commits++;
      c.commit(baseBox.id, codec.decode(doc('mine'), 1));
    }

    c.addEditorCommit(commit, boxId: baseBox.id, beforeExternal: (_, _) => commits == 0 ? commit : null);
    await nb.checkFile(copyPath()).timeout(within);
    await nb.flush();
    expect((commits, File(copyPath()).existsSync(), nb.pageFileForTest(id)), (1, false, originalPath()));
    for (final page in [c.page, read(originalPath())]) {
      final box = page.node(baseBox.id)! as BoxRecord;
      expect((box.snapshotText, box.conflicts.length), ('mine', 1));
      expect(box.conflicts.single.node, theirs.toRaw());
    }
  });

  test('a draft that collides, and the merge would lose a recorded version: the original keeps it', () async {
    await start();
    File(copyPath()).writeAsStringSync(
      writePage(read(copyPath()).replaceNode(withRawRecords(baseBox, '[$newerRecord]'))),
    );
    await nb.checkFile(copyPath());
    final c = nb.current!;
    expect(rawRecordsOf(c.page, baseBox.id), '[$newerRecord]');
    final codec = modules.codecs.codecFor('noted.note')!;
    final record = c.page.node(baseBox.id)! as BoxRecord;
    final theirs = commitBox(record, codec, codec.decode(doc('theirs'), 1), device: 'other');
    File(originalPath()).writeAsStringSync(writePage(c.page.replaceNode(theirs)));
    var commits = 0;
    void commit() {
      commits++;
      c.commit(baseBox.id, codec.decode(doc('mine'), 1));
    }

    c.addEditorCommit(commit, boxId: baseBox.id, beforeExternal: (_, _) => commits == 0 ? commit : null);
    await nb.checkFile(copyPath()).timeout(within);
    await nb.flush();
    expect(commits, 1);
    expect((c.page.node(baseBox.id)! as BoxRecord).snapshotText, 'mine');
    expect(rawRecordsOf(c.page, baseBox.id), '[$newerRecord]');
    expect(rawRecords(File(originalPath()), baseBox.id), '[$newerRecord]');
  });

  group('the retired copy (codex t8 pre-merge R-1)', () {
    test('a box deleted before the merge is not brought back by the copy\'s re-check', () async {
      await start();
      final a = noteBox(
        'only in the original',
        at: const Bounds(400, 10, 200, 40),
      );
      nb.current!.delete(baseBox.id); // not saved yet: the copy still holds it
      File(originalPath()).writeAsStringSync(
        writePage(read(copyPath()).removeNode(baseBox.id).insertNode(a)),
      );
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      expect(File(copyPath()).existsSync(), isFalse);
      expect(
        await entries(),
        contains(id),
        reason: 'the copy, with the box, is kept',
      );
      expect(read(originalPath()).node(baseBox.id), isNull);
      await nb.createPage(); // the page is left
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect(disk.node(baseBox.id), isNull, reason: 'the user deleted it');
      expect(disk.node(a.id), isNotNull);
      expect(await entries(), isEmpty, reason: 'the re-check retired the copy');
    });

    test('(t) the copy\'s entry holds the user\'s own deletion in its first write', () async {
      await start();
      final a = noteBox(
        'only in the original',
        at: const Bounds(400, 10, 200, 40),
      );
      nb.current!.delete(baseBox.id); // not saved yet: the copy still holds it
      File(originalPath()).writeAsStringSync(
        writePage(read(copyPath()).removeNode(baseBox.id).insertNode(a)),
      );
      // The entry's file as the keep first wrote it, read at its read-back.
      final firstWrite = <String>[];
      nb.recoveryStoreForTest!.hook = (p) async {
        if (p != 'verify') return;
        for (final f in recDir.listSync()) {
          if (f is File && f.path.endsWith('.entry')) firstWrite.add(f.readAsStringSync());
        }
      };
      await nb.checkFile(copyPath()).timeout(within);
      nb.recoveryStoreForTest!.hook = null;
      expect(firstWrite, hasLength(1));
      expect(firstWrite.single, contains('"consumed"'));
      expect(
        (((jsonDecode(firstWrite.single) as Map)['consumed'] as Map)['own'] as Map)['deleted'],
        contains(baseBox.id),
        reason: 'the user\'s deletion is in the mark\'s first write',
      );
    });

    test('an issue settled before the merge is not brought back by the copy\'s re-check', () async {
      await start();
      final theirs = noteBox('theirs', at: const Bounds(10, 900, 200, 40));
      final conflicted = baseBox.withConflicts([
        BoxConflict.other(node: theirs.toRaw(), at: 1),
      ]);
      File(
        copyPath(),
      ).writeAsStringSync(writePage(read(copyPath()).replaceNode(conflicted)));
      await nb.checkFile(copyPath()).timeout(within); // the page takes it in
      final c = nb.current!;
      expect((c.page.node(baseBox.id)! as BoxRecord).isConflicted, isTrue);
      c.resolveKeepMine(baseBox.id); // not saved yet
      // The original comes back with A and without the record.
      final a = noteBox(
        'only in the original',
        at: const Bounds(400, 10, 200, 40),
      );
      File(originalPath()).writeAsStringSync(
        writePage(read(copyPath()).replaceNode(baseBox).insertNode(a)),
      );
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      expect(
        (read(originalPath()).node(baseBox.id)! as BoxRecord).isConflicted,
        isFalse,
      );
      await nb.createPage();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect(
        (disk.node(baseBox.id)! as BoxRecord).isConflicted,
        isFalse,
        reason: 'the user settled it',
      );
      expect(disk.node(a.id), isNotNull);
      expect(await entries(), isEmpty);
    });
  });

  group('seams', () {
    test('an edit typed between the read-back and the re-point is kept and saved into the original', () async {
      await start();
      final a = originalArrives();
      final e = type('E');
      BoxRecord? late;
      nb.syncHook = (point, _) async {
        if (point == 'own-copy-published') {
          late = type('typed late', at: const Bounds(10, 600, 0, 0));
        }
      };
      await nb.checkFile(copyPath()).timeout(within);
      nb.syncHook = null;
      expect(late, isNotNull);
      await expectMerged(a, [e, late!]);
    });

    test('Codex R-1: a merge that fails on the screen after the re-point is skipped, the copy retires, and the next save and a reload hold everything', () async {
      await start(armed: true);
      final armedCodec = modules.codecs.codecFor('test.armed')!;
      final c = nb.current!;
      final x = commitBox(
        createBox(armedCodec, const Bounds(10, 700, 200, 40)),
        armedCodec,
        armedCodec.decode(doc('x base'), 1),
      );
      c.insertBox(x);
      await nb.flush();
      final a = originalArrives();
      // The original also changed the armed box, so the later edit conflicts.
      final orig = read(originalPath());
      File(originalPath()).writeAsStringSync(
        writePage(
          orig.replaceNode(
            commitBox(
              orig.node(x.id)! as BoxRecord,
              armedCodec,
              armedCodec.decode(doc('x theirs'), 1),
            ),
          ),
        ),
      );
      final e = type('E');
      late String snapshotText;
      final contentCalls = <String>[];
      nb.onPageContent = (_, page) => contentCalls.add(page.id);
      var originalAtDelete = <String>{};
      nb.syncHook = (point, _) async {
        if (point == 'copy-deleted') {
          // The copy goes only once the original holds its content.
          originalAtDelete = ids(read(originalPath()));
        }
        if (point != 'own-copy-published') return;
        // The original holds the snapshot's content. Edit after the snapshot,
        // then the screen's merge fails.
        snapshotText = writePage(nb.current!.page);
        nb.current!.commit(x.id, armedCodec.decode(doc('x late'), 1));
        ArmedCodec.armed = true;
      };
      await nb.checkFile(copyPath()).timeout(within);
      nb.syncHook = null;
      final pageAfter = nb.current!.page;
      expect(contentCalls, isNot(contains(id)), reason: 'no content for the failed apply');
      expect(originalAtDelete, containsAll({a.id, e.id, x.id}));
      expect(
        (pageAfter.node(x.id)! as BoxRecord).snapshotText,
        'x late',
        reason: 'the late edit is on screen',
      );
      expect(pageAfter.node(a.id), isNull, reason: 'the screen did not take it in');
      expect(nb.baseTextForTest, snapshotText, reason: 'the base is the snapshot');
      // Published and re-pointed; the copy retired only after its content was
      // in the original.
      expect(nb.pageFileForTest(id), originalPath());
      final disk = read(originalPath());
      expect(ids(disk), containsAll({baseBox.id, a.id, e.id, x.id}));
      expect((disk.node(x.id)! as BoxRecord).snapshotText, 'x theirs');
      expect(File(copyPath()).existsSync(), isFalse);
      expect(await entries(), contains(id));
      expect(nb.unreadable, isEmpty);

      // The fault goes away: the next save takes the original in.
      ArmedCodec.armed = false;
      await nb.flush();
      final saved = read(originalPath());
      expect(ids(saved), containsAll({baseBox.id, a.id, e.id, x.id}));
      expect((saved.node(x.id)! as BoxRecord).snapshotText, 'x late');
      expect(ids(nb.current!.page), containsAll({a.id, e.id}));
      // A reload holds the copy's content and the later edit.
      nb.dispose();
      modules = buildModules();
      modules.register(ArmedModule(modules.moduleFor('noted.note')!));
      nb = make(PageStore(dir));
      await nb.load();
      if (nb.currentId != id) await nb.open(id);
      final reloaded = nb.current!.page;
      expect(ids(reloaded), containsAll({baseBox.id, a.id, e.id, x.id}));
      expect((reloaded.node(x.id)! as BoxRecord).snapshotText, 'x late');
    });

    test('the original replaced before the publish: refused, merged again, nothing lost', () async {
      await start();
      final a = originalArrives();
      final e = type('E');
      final b = noteBox(
        'written meanwhile',
        at: const Bounds(400, 300, 200, 40),
      );
      var rounds = 0;
      nb.syncHook = (point, path) async {
        if (point == 'own-copy-merged' && rounds++ == 0) {
          File(path).writeAsStringSync(writePage(read(path).insertNode(b)));
        }
      };
      await nb.checkFile(copyPath()).timeout(within);
      nb.syncHook = null;
      expect(rounds, 2);
      await expectMerged(a, [e, b]);
    });

    test('a save queued after the merge for the pending edit does not put the older snapshot over it once the page has closed', () async {
      await start(leaveSaveLimit: const Duration(milliseconds: 300));
      final next = await nb.createPage();
      await nb.open(id);
      final a = originalArrives();
      final e = type('E'); // pending: the snapshot the merge is made over
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      // A save of what is pending is held in its look at the file; the leave's
      // save waits behind it and times out, and the page closes.
      final gate = Completer<void>();
      final reached = Completer<void>();
      var fired = false;
      nb.syncHook = (point, _) async {
        if (point != 'check-start' || fired) return;
        fired = true;
        reached.complete();
        await gate.future;
      };
      unawaited(nb.flush());
      await reached.future.timeout(within);
      await nb.open(next).timeout(within);
      expect(nb.currentId, next, reason: 'the page closed while the save was held');
      nb.syncHook = null;
      gate.complete();
      await nb.flush();
      // The save the gate held ends on its own clock: wait for what it writes, not for a fixed time.
      await realIoUntil(
        () {
          Set<String> got;
          try {
            got = ids(read(originalPath()));
          } on Object {
            return false; // read while the file is being replaced
          }
          // A stale write that is corrected later must not pass: E without A is wrong at once.
          if (got.contains(e.id) && !got.contains(a.id)) fail('the original held E without A: a stale write');
          return got.containsAll({baseBox.id, a.id, e.id});
        },
        'the held save to write the merged page',
      );
      expect(ids(read(originalPath())), containsAll({baseBox.id, a.id, e.id}));
    });

    test('the page left at that seam: nothing is re-pointed, and the copy merges closed later', () async {
      await start(leaveSaveLimit: const Duration(milliseconds: 300));
      final a = originalArrives();
      final e = type('E');
      await nb.flush();
      final next = await nb.createPage();
      await nb.open(id);
      Future<void>? leaving;
      nb.syncHook = (point, _) async {
        if (point != 'own-copy-published' || leaving != null) return;
        // Left from outside the job, which it waits for up to its limit.
        leaving = Zone.root.run(() => nb.open(next));
        final end = DateTime.now().add(within);
        while (nb.currentId == id && DateTime.now().isBefore(end)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      };
      await nb.checkFile(copyPath()).timeout(const Duration(seconds: 10));
      nb.syncHook = null;
      await leaving;
      expect(nb.currentId, next);
      expect(
        File(copyPath()).existsSync(),
        isTrue,
        reason: 'nothing was retired',
      );
      // The leave did not wait for its save. While that runs the page is busy, and a
      // check only lists the original; the next one after it merges.
      await realIoUntil(() => nb.unsavedDescription == null, "the leave's save to end");
      // The page is closed and shown from the copy, which gives way to its
      // original (design 2026-12-02-01): the copy's own check merges nothing and
      // looks at the original, which gives the page back to it; the copy is then
      // listed as waiting for it and merged by the next retry.
      await nb.checkFile(copyPath()).timeout(within);
      await nb.checkFile(originalPath()).timeout(within);
      await nb.checkFolders().timeout(within);
      expect(File(copyPath()).existsSync(), isFalse);
      expect(ids(read(originalPath())), containsAll({baseBox.id, a.id, e.id}));
      await nb.filesChanged([originalPath(), copyPath()]);
      expect(nb.pageFileForTest(id), originalPath());
      await nb.open(id);
      expect(ids(nb.current!.page), containsAll({baseBox.id, a.id, e.id}));
    });

    test(
      'the original not downloaded: not now, then its download event merges it',
      () async {
        await start();
        addTearDown(() => debugDatalessPaths = null);
        final asked = <String>[];
        nb.askDownload = (p) async {
          asked.add(p);
          return null;
        };
        final a = originalArrives();
        final e = type('E');
        debugMarkDataless(originalPath());
        await nb.checkFile(copyPath()).timeout(within);
        expectNotMerged(a);
        expect(asked, contains(originalPath()));
        debugUnmarkDataless(originalPath());
        await nb.filesChanged([originalPath()]).timeout(within);
        await expectMerged(a, [e]);
      },
    );

    test('the copy changed by another writer: not now, then merged', () async {
      await start();
      final a = originalArrives();
      final c = noteBox(
        'written into the copy',
        at: const Bounds(400, 600, 200, 40),
      );
      // Another writer adds C to the copy, and A to the original's base too.
      File(copyPath())
          .writeAsStringSync(writePage(read(copyPath()).insertNode(c)));
      await nb.checkFile(copyPath()).timeout(within);
      expectNotMerged(a);
      expect(
        nb.current!.page.node(c.id),
        isNotNull,
        reason: 'the page took in the change first',
      );
      await nb.folderTickForTest().timeout(within);
      await expectMerged(a, [c]);
    });

    test('a merge that drops something writes nothing, and is not tried again until a file changes', () async {
      await start();
      final a = originalArrives();
      final originalText = File(originalPath()).readAsStringSync();
      nb.conflictMergeHook = (p) => p.removeNode(a.id);
      await nb.checkFile(copyPath()).timeout(within);
      nb.conflictMergeHook = null;
      expect(File(originalPath()).readAsStringSync(), originalText);
      expectNotMerged(a);
      // A1 (design 3.1, 0200): recorded through the own-copy writer, not listed:
      // the page keeps saving to its own file.
      final p = nb.pendingReconcileForTest.single;
      expect(p.own, isTrue);
      expect(p.kind, PendingKind.permanent);
      expect(p.cause, PendingCause.dropsData);
      expect(p.triggers, {RetryOn.copyChanged, RetryOn.originalChanged});
      expect(p.ownedCopy, copyPath());
      expect(p.lastError, '_DropsData');
      expect(nb.unreadable, isEmpty, reason: 'the own file is never listed');
      expect(nb.pageFileForTest(id), copyPath());
      await nb.folderTickForTest().timeout(within);
      expectNotMerged(a);
      // The page's next save changes the copy's text: tried again.
      final e = type('E');
      await nb.flush();
      await nb.folderTickForTest().timeout(within);
      await expectMerged(a, [e]);
      expect(nb.pendingReconcileForTest, isEmpty, reason: 'merged: nothing pending');
    });

    test('a merge the page reader could not read back writes nothing, and is not tried again until a file changes', () async {
      await start();
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).insertNode(nestedBox('deep', 'r-1', depth: 1))));
      await nb.checkFile(copyPath()).timeout(within);
      final original = writePage(read(copyPath()).replaceNode(nestedBox('deep', 'r-2')));
      File(originalPath()).writeAsStringSync(original);
      var merges = 0;
      nb.conflictMergeHook = (p) {
        merges++;
        return p;
      };
      for (var i = 0; i < 3; i++) {
        await nb.checkFile(copyPath()).timeout(within);
        await nb.folderTickForTest().timeout(within);
      }
      nb.conflictMergeHook = null;
      final p = nb.pendingReconcileForTest.single;
      expect(p.own, isTrue);
      expect(p.cause, PendingCause.dropsData);
      expect(p.reason, contains('could not be read back'));
      expect(merges, 1);
      expect(File(originalPath()).readAsStringSync(), original);
      expect(nb.pageFileForTest(id), copyPath());
    });

    test('A1: an own-file refusal is dropped when the page is no longer the open one, and never shadows a listed row', () async {
      await start();
      final a = originalArrives();
      nb.conflictMergeHook = (p) => p.removeNode(a.id);
      await nb.checkFile(copyPath()).timeout(within);
      nb.conflictMergeHook = null;
      expect(nb.pendingReconcileForTest.where((p) => p.own), hasLength(1));
      await nb.createPage(); // the page closes
      await nb.folderTickForTest().timeout(within);
      expect(nb.pendingReconcileForTest.where((p) => p.own), isEmpty, reason: 'nothing stale is kept for a page that is not open');
    });

    test('A1: the retire of the copy fails after the merge: listed as pending (transient), the next check retires it', () async {
      await start();
      final a = originalArrives();
      nb.recoveryStoreForTest!.hook = (p) async => throw const FileSystemException('recovery is full');
      await nb.checkFile(copyPath()).timeout(within);
      nb.recoveryStoreForTest!.hook = null;
      expect(nb.pageFileForTest(id), originalPath(), reason: 'the page is at the original: merged');
      expect(ids(read(originalPath())), contains(a.id));
      final p = nb.pendingReconcileForTest.single;
      expect(p.kind, PendingKind.transient);
      expect(p.ownedCopy, copyPath());
      expect(File(copyPath()).existsSync(), isTrue, reason: 'never deleted without the keep');
      await nb.folderTickForTest().timeout(within);
      expect(File(copyPath()).existsSync(), isFalse);
      expect(nb.pendingReconcileForTest, isEmpty);
    });
  });

  // One CoordinationCheck for the merge: taken before the page is written, and
  // handed to the delete of the copy.
  test('the root is released after the merged page is written: the copy stays, and goes once the root is back', () async {
    await start();
    final root = dir.resolveSymbolicLinksSync();
    registerCoordinator(root, _PassThrough());
    addTearDown(() => debugResetCoordination([root]));
    final a = originalArrives();
    var released = 0;
    nb.syncHook = (point, path) async {
      if (point == 'own-copy-published' && ++released == 1) {
        unregisterCoordinator(root);
      }
    };
    await nb.checkFile(copyPath()).timeout(within);
    nb.syncHook = null;
    expect(released, 1);
    expect(nb.pageFileForTest(id), originalPath(), reason: 'merged');
    expect(ids(read(originalPath())), {baseBox.id, a.id});
    expect(
      File(copyPath()).existsSync(),
      isTrue,
      reason: 'deleted with no coordination',
    );
    final p = nb.pendingReconcileForTest.single;
    expect(p.kind, PendingKind.transient);
    expect(p.ownedCopy, copyPath());
    registerCoordinator(root, _PassThrough());
    await nb.checkFolders().timeout(within);
    await until(
      () => !File(copyPath()).existsSync(),
      what: 'the copy to be retired',
    );
    await nb.flush();
    expect(nb.pendingReconcileForTest, isEmpty);
    final boxes = [for (final n in read(originalPath()).nodes) n.id];
    expect(boxes..sort(), [baseBox.id, a.id]..sort(), reason: 'none doubled');
  });

  // Codex discovery (folder-access) R-2: the merged page rides the round's check.
  test('R-2 (discovery): the root is released before the merged page is written: nothing is written, and it merges once the root is back', () async {
    await start();
    final root = dir.resolveSymbolicLinksSync();
    registerCoordinator(root, _PassThrough());
    addTearDown(() => debugResetCoordination([root]));
    final a = originalArrives();
    final e = type('E');
    final was = File(originalPath()).readAsStringSync();
    var released = 0;
    nb.syncHook = (point, path) async {
      if (point == 'own-copy-merged' && ++released == 1) unregisterCoordinator(root);
    };
    await nb.checkFile(copyPath()).timeout(within);
    nb.syncHook = null;
    expect(released, 1);
    expect(File(originalPath()).readAsStringSync(), was, reason: 'written with no coordination');
    expect(File(copyPath()).existsSync(), isTrue);
    expect(nb.trouble.isTrouble, isFalse);
    registerCoordinator(root, _PassThrough());
    await nb.checkFolders().timeout(within);
    await until(() => !File(copyPath()).existsSync(), what: 'the copy to be merged');
    await nb.flush();
    await expectMerged(a, [e]);
  });

  // Area-2 2026-12-21, R-5.
  test('an original with a byte order mark is merged into the open copy and keeps the mark', () async {
    await start();
    final a = originalArrives();
    addByteOrderMark(File(originalPath()));
    final e = type('E');
    await nb.checkFile(copyPath()).timeout(within);
    await expectMerged(a, [e]);
    readMarkedPage(File(originalPath()));
  });

  // Area-2 2026-12-21, R-3.
  for (final stamps in [true, false]) {
    test('a recorded version of the original this build can not read stops the merge (${stamps ? 'stamped' : 'no file stamps'})', () async {
      await start();
      noFileStampsForTest = !stamps;
      addTearDown(() => noFileStampsForTest = false);
      final a = originalArrives();
      File(originalPath()).writeAsStringSync(
        writePage(read(originalPath()).replaceNode(withRawRecords(baseBox, '[$newerRecord]'))),
      );
      final originalText = File(originalPath()).readAsStringSync();
      final e = type('E');
      await nb.checkFile(copyPath()).timeout(within);
      await nb.flush();
      await nb.folderTickForTest().timeout(within);
      // The page on screen lacks the record, so it can't take the original's place.
      expect(File(originalPath()).readAsStringSync(), originalText);
      expectNotMerged(a);
      expect(ids(read(copyPath())), contains(e.id));
      final p = nb.pendingReconcileForTest.single;
      expect(p.cause, PendingCause.dropsData);
      final tried = p.retries;
      await nb.folderTickForTest().timeout(within);
      await nb.checkFolders();
      expect(nb.pendingReconcileForTest.single.retries, tried, reason: 'not tried again until a file changes');
    });
  }
}
