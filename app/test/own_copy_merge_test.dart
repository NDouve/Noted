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
import 'package:noted_box_ai/noted_box_ai.dart' show AiBoxData;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugMarkDataless, debugUnmarkDataless, debugDatalessPaths;

import 'support/armed_module.dart';
import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart' show realIoUntil;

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

void main() {
  const id = 'p1';
  const within = Duration(seconds: 5);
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
    BoxRecord Function()? makeBase,
    bool armed = false,
    PageStore Function(Directory)? store,
    Duration leaveSaveLimit = const Duration(seconds: 5),
  }) async {
    dir = await Directory.systemTemp.createTemp('noted_own_copy');
    recDir = Directory('${dir.path}-rec');
    modules = buildModules();
    if (armed) modules.register(ArmedModule(modules.moduleFor('noted.note')!));
    baseBox = makeBase?.call() ?? noteBox('base');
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

    // Codex review of ada3e5a5: Place both of an AI box with a code, the copy edited
    // once, and the original merged before the copy's save lands. The placed box is
    // on screen, so it is in the merged page, but it is not in the file: it still
    // carries the record, and after a revert the placed text survives.
    test('Place both of an AI box with a code, edited once, merged before the save, then a revert: the record stays required', () async {
      late AiBoxData Function(BoxRecord) dataOf;
      AiBoxData withText(AiBoxData d, String text) => AiBoxData({...d.json, 'document': doc(text)['document']});
      await start(
        makeBase: () {
          final codec = modules.codecs.codecFor(aiBoxTypeId)!;
          dataOf = (b) => codec.decode(b.data!.decode(), 1) as AiBoxData;
          final settings = {
            'v': 1,
            'access': {
              'codes': [
                BoxSettingsCode.entry(
                  id: 'code1',
                  role: AiCodeRole.writer,
                  label: 'L',
                  hash: aiKeyHash('key-1'),
                  created: DateTime.utc(2026, 12, 1),
                  box: 'placeholder',
                  page: 'p',
                ),
              ],
            },
          };
          final empty = createBox(codec, const Bounds(10, 10, 200, 40));
          return commitBox(empty, codec, withText(AiBoxData(dataWithSettings(dataOf(empty).json, settings)), 'base'));
        },
      );
      final codec = modules.codecs.codecFor(aiBoxTypeId)!;
      final theirs = commitBox(baseBox, codec, withText(dataOf(baseBox), 'theirs'));
      final conflicted = baseBox.withConflicts([BoxConflict.other(node: theirs.toRaw(), at: 1)]);
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(conflicted)));
      await nb.checkFile(copyPath()).timeout(within); // the page takes the record in
      final c = nb.current!;
      expect((c.page.node(baseBox.id)! as BoxRecord).isConflicted, isTrue);
      c.resolveKeepBoth(baseBox.id);
      final placed = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != baseBox.id);
      expect(c.editBox(placed.id, withText(dataOf(placed), 'placed, edited once')), isNotNull);
      // The original comes back without the record, and the merge runs before any save.
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      final preMerge = writePage(read(copyPath()).replaceNode(baseBox).insertNode(a));
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      await nb.createPage(); // the page is left
      File(originalPath()).writeAsStringSync(preMerge); // sync puts back the pre-merge original
      bool recorded() => read(originalPath()).nodes.whereType<BoxRecord>().any(
        (b) => b.conflicts.any((k) => k.node == theirs.toRaw()) || b.snapshotText == theirs.snapshotText,
      );
      await nb.recheckConsumedCopiesForTest();
      if ((await entries()).isEmpty) expect(recorded(), isTrue, reason: 'the entry is gone, so the copy\'s version is on the page or recorded');
      await nb.recheckConsumedCopiesForTest();
      expect(recorded(), isTrue, reason: 'the copy\'s version is on the page or recorded');
    });

    // The box the original brings (`a`, of the same type) is absent from the copy but
    // is in the file just published: it is not "added since" and carries no record.
    // Red when the added-since test is made against the copy alone.
    test('an issue settled before the merge stays settled with a same-type box the merge brought', () async {
      await start();
      final unrelated = noteBox('unrelated', at: const Bounds(10, 400, 200, 40));
      nb.current!.insertBox(unrelated);
      await nb.flush();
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
      final a = noteBox(
        'only in the original',
        at: const Bounds(400, 10, 200, 40),
      );
      File(originalPath()).writeAsStringSync(
        writePage(read(copyPath()).replaceNode(baseBox).insertNode(a)),
      );
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      await nb.createPage();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect((disk.node(baseBox.id)! as BoxRecord).isConflicted, isFalse, reason: 'the user settled it');
      expect(disk.node(unrelated.id), isNotNull);
      expect(await entries(), isEmpty);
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

  // Design t3-held-version (run 2026-12-18-01, task 3): which boxes carry a
  // record the user hasn't settled, decided by heldVersion with the page's
  // carriers and madeHere; and a settled copy box that records alternatives.
  group('held version over a page (task 3)', () {
    // [theirs]'s version is on the file's page: shown, or recorded on a box.
    bool survives(NotedPage p, BoxRecord theirs) => p.nodes.whereType<BoxRecord>().any(
      (b) => b.snapshotText == theirs.snapshotText || conflictEntries(b).any((e) => e.text.contains(theirs.toRaw().text)),
    );

    // The copy holds A recording each of [records]; the page takes it in, the
    // original arrives without them and is merged, so the mark exists.
    Future<String> mergedWith(List<BoxConflict> records, {BoxRecord Function(BoxRecord)? shown}) async {
      final copyBox = (shown?.call(baseBox) ?? baseBox).withConflicts(records);
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(copyBox)));
      await nb.checkFile(copyPath()).timeout(within); // the page takes the records in
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      final preMerge = writePage(read(copyPath()).replaceNode(baseBox.withConflicts(const [])).insertNode(a));
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      expect(await entries(), contains(id), reason: 'the copy is kept in recovery, with its mark');
      return preMerge;
    }

    BoxConflict recorded(CanvasController c, BoxRecord version) =>
        (c.page.node(baseBox.id)! as BoxRecord).conflicts.firstWhere((k) => k.node == version.toRaw());

    // R-4: an unrelated note typed after the merge, not yet saved, carries nothing.
    test('R-4: an unrelated unsaved note doesn\'t keep a kept-away record required', () async {
      await start();
      final theirs = noteBox('theirs B', at: const Bounds(10, 900, 200, 40));
      final preMerge = await mergedWith([BoxConflict.other(node: theirs.toRaw(), at: 1)]);
      final c = nb.current!;
      type('U unrelated'); // unsaved, a note: today's type clause counted it as carrying B
      c.resolveKeepMine(baseBox.id); // Keep this version: B is settled
      await nb.flush();
      await nb.createPage(); // the page is left
      File(originalPath()).writeAsStringSync(preMerge); // sync puts the pre-merge original back
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      expect(survives(read(originalPath()), theirs), isFalse, reason: 'B was settled; it is not brought back');
      expect(await entries(), isEmpty, reason: 'nothing is required any more: the entry retires');
    });

    // B1a: a placed copy edited twice before the autosave carries C by the
    // command's carriers, whatever its type or its revisions.
    test('B1a: Place both C, edited twice before the save: C stays required after a revert', () async {
      await start();
      final theirs = noteBox('theirs C', at: const Bounds(10, 900, 200, 40));
      final cRec = BoxConflict.other(node: theirs.toRaw(), at: 1);
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox.withConflicts([cRec]))));
      await nb.checkFile(copyPath()).timeout(within);
      final c = nb.current!;
      c.resolveKeepBoth(baseBox.id); // X is a copy of C, without a mark yet
      final x = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != baseBox.id);
      final codec = modules.codecs.codecFor('noted.note')!;
      c.commit(x.id, codec.decode(doc('X edit 1'), 1));
      c.commit(x.id, codec.decode(doc('X edit 2'), 1));
      expect(c.carriers[x.id], isNotNull, reason: 'the command wrote carriers when it made the box');
      expect(c.madeHere, isNot(contains(x.id)), reason: 'Place both\'s box is not a box made here by anything else');
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      final preMerge = writePage(read(copyPath()).replaceNode(baseBox).insertNode(a));
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.checkFile(copyPath()).timeout(within); // the first mark is written here
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge); // sync restores the pre-merge file
      await nb.recheckConsumedCopiesForTest();
      final kept = (await entries()).isNotEmpty;
      expect(kept || survives(read(originalPath()), theirs), isTrue, reason: 'C is on the page, recorded, or the entry is kept');
      await nb.recheckConsumedCopiesForTest();
      expect((await entries()).isNotEmpty || survives(read(originalPath()), theirs), isTrue);
    });

    // B1b: with a mark: Place both C, edit, delete, Undo, then Keep B.
    test('B1b: Place both C, edit twice, delete, Undo, Keep B before the save: C required, B settled', () async {
      await start();
      final cV = noteBox('theirs C', at: const Bounds(10, 900, 200, 40));
      final bV = noteBox('theirs B', at: const Bounds(10, 1000, 200, 40));
      final preMerge = await mergedWith([
        BoxConflict.other(node: cV.toRaw(), at: 1),
        BoxConflict.other(node: bV.toRaw(), at: 2),
      ]);
      final c = nb.current!;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, cV));
      final x = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != baseBox.id);
      final codec = modules.codecs.codecFor('noted.note')!;
      c.commit(x.id, codec.decode(doc('X edit 1'), 1));
      c.commit(x.id, codec.decode(doc('X edit 2'), 1));
      c.delete(x.id);
      c.undo();
      expect(c.page.node(x.id), isNotNull);
      expect(c.carriers[x.id], isNotNull, reason: 'carriers survive delete and Undo');
      c.resolveKeepMine(baseBox.id, conflict: recorded(c, bV));
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect((await entries()).isNotEmpty || survives(disk, cV), isTrue, reason: 'C is required: the placed copy is gone with the revert');
      expect(survives(disk, bV), isFalse, reason: 'B was settled');
    });

    // B1c: the placed copy is saved, then the process restarts: the page state
    // (carriers, madeHere) is gone, but C was already required by the save before it.
    // guard: no app-level mutation turns this red (the type clause that keeps C is
    // a core rule); the core test is B1c in `heldVersion over a page`,
    // held_version_test.dart.
    test('guard: B1c: Place both C, edit twice, save, restart, Keep B: carriers are gone, C stays required', () async {
      await start();
      final cV = noteBox('theirs C', at: const Bounds(10, 900, 200, 40));
      final bV = noteBox('theirs B', at: const Bounds(10, 1000, 200, 40));
      final preMerge = await mergedWith([
        BoxConflict.other(node: cV.toRaw(), at: 1),
        BoxConflict.other(node: bV.toRaw(), at: 2),
      ]);
      var c = nb.current!;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, cV));
      final x = c.page.nodes.whereType<BoxRecord>().firstWhere((b) => b.id != baseBox.id);
      final codec = modules.codecs.codecFor('noted.note')!;
      c.commit(x.id, codec.decode(doc('X edit 1'), 1));
      c.commit(x.id, codec.decode(doc('X edit 2'), 1));
      await nb.flush();
      nb.dispose(); // the restart
      nb = make(PageStore(dir));
      await nb.load();
      if (nb.currentId != id) await nb.open(id);
      c = nb.current!;
      expect(c.carriers, isEmpty, reason: 'the page state is not kept over a restart (register T3-1)');
      expect(c.madeHere, isEmpty);
      c.resolveKeepMine(baseBox.id, conflict: recorded(c, bV));
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect((await entries()).isNotEmpty || survives(disk, cV), isTrue, reason: 'C is required: the placed copy is gone with the revert');
      expect(survives(disk, bV), isFalse, reason: 'B was settled');
    });

    // Rule 9 (DR3 R-1): a placed version is a requirement of its own, also when the
    // original box it was placed from is deleted; the revert takes the placed box away.
    test('rule 9: Place both B, delete the original, sync restores it: B is recorded again', () async {
      await start();
      final bV = noteBox('theirs B', at: const Bounds(10, 900, 200, 40));
      final preMerge = await mergedWith([BoxConflict.other(node: bV.toRaw(), at: 1)]);
      final c = nb.current!;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, bV));
      c.delete(baseBox.id);
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      expect(survives(read(originalPath()), bV), isTrue, reason: 'the placed B is on the page or recorded');
    });

    // The page takes in a copy holding A that records [records], and the original
    // holds neither A nor them: what a revert must bring back is A as well.
    Future<String> mergedNeither(List<BoxConflict> records) async {
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox.withConflicts(records))));
      await nb.checkFile(copyPath()).timeout(within);
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      final preMerge = writePage(read(copyPath()).removeNode(baseBox.id).insertNode(a));
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.checkFile(copyPath()).timeout(within);
      expect(nb.pageFileForTest(id), originalPath());
      expect(await entries(), contains(id), reason: 'the copy is kept in recovery, with its mark');
      return preMerge;
    }

    // RB-1 (and discovery R-1): the delete of A after Place both is undone: A is
    // required again, so the revert can't take its copy version away for good.
    test('RB-1: Place both B, delete A before the save, save, Undo, save, leave, revert: A is back', () async {
      await start();
      final bV = noteBox('theirs B', at: const Bounds(10, 900, 200, 40));
      final preMerge = await mergedNeither([BoxConflict.other(node: bV.toRaw(), at: 1)]);
      final c = nb.current!;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, bV));
      c.delete(baseBox.id);
      await nb.flush();
      c.undo();
      expect(c.page.node(baseBox.id), isNotNull, reason: 'the delete is undone');
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect(disk.node(baseBox.id), isNotNull, reason: 'A, the copy\'s version, is back or still recorded');
      expect(survives(disk, bV), isTrue, reason: 'B too');
    });

    // The earlier design-review-3 R-1: a save between Place both and the delete.
    test('design-review-3 R-1: Place both B, save, delete A, save, revert: B stays required', () async {
      await start();
      final bV = noteBox('theirs B', at: const Bounds(10, 900, 200, 40));
      final preMerge = await mergedNeither([BoxConflict.other(node: bV.toRaw(), at: 1)]);
      final c = nb.current!;
      final element = recorded(c, bV).raw;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, bV));
      // RV2-5: the controller keeps the element as it was recorded, not only its node.
      expect(c.placedFrom[baseBox.id], {element});
      await nb.flush(); // the autosave advances the base: A no longer records B
      c.delete(baseBox.id);
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      expect(survives(read(originalPath()), bV), isTrue, reason: 'the placed B is on the page or recorded');
    });

    // DR2 R-2: A records D, and B and C; C records D. Place both D, Keep A against
    // C and then against B, saving each; the placed D is gone with the revert.
    test('DR2 R-2: B and C are settled as versions; D, nested in C, stays required and is recorded on A', () async {
      await start();
      final dV = noteBox('theirs D', at: const Bounds(10, 900, 200, 40));
      final cV = noteBox('theirs C', at: const Bounds(10, 950, 200, 40)).withConflicts([BoxConflict.other(node: dV.toRaw(), at: 1)]);
      final bV = noteBox('theirs B', at: const Bounds(10, 1000, 200, 40));
      final preMerge = await mergedWith([
        BoxConflict.other(node: dV.toRaw(), at: 1),
        BoxConflict.other(node: cV.toRaw(), at: 2),
        BoxConflict.other(node: bV.toRaw(), at: 3),
      ]);
      final c = nb.current!;
      c.resolveKeepBoth(baseBox.id, conflict: recorded(c, dV)); // the placed D is a box of its own
      await nb.flush();
      c.resolveKeepMine(baseBox.id, conflict: recorded(c, cV)); // C is settled; D nested in it is not
      await nb.flush();
      c.resolveKeepMine(baseBox.id, conflict: recorded(c, bV));
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge); // sync restores the bare A: the placed D is gone
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      final disk = read(originalPath());
      expect((await entries()).isNotEmpty || survives(disk, dV), isTrue, reason: 'D is on the page or recorded: it stays required');
      expect(survives(disk, bV), isFalse, reason: 'B was settled');
      expect(
        conflictEntries(disk.node(baseBox.id)! as BoxRecord).any((e) => e.text.contains(cV.toRaw().text)),
        isFalse,
        reason: 'C was settled as a version, only its descendant D comes back',
      );
    });

    // R-1: the merged box records C and B, and B records C; Place both C, Keep B.
    // guard: no mutation of heldVersion turns this red, because the redo merges the
    // whole copy again and C comes back with it; the red is carried by the core
    // tests `heldVersion over a page` R-1 and `conflict_copy_test` R-1 (redo).
    test('guard: R-1 (run-diff-7): a settled parent keeps its nested alternative across a revert and a re-check', () async {
      // The page opens from the copy, whose box is B, recording C; the original's is A
      // (another box's version at B's id, not edited from B), so A is shown and B recorded.
      late BoxRecord cV;
      await start(
        makeBase: () {
          cV = noteBox('theirs C', at: const Bounds(10, 900, 200, 40));
          return noteBox('theirs B').withConflicts([BoxConflict.other(node: cV.toRaw(), at: 1)]);
        },
      );
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      final aBox = noteBox('A').withId(baseBox.id);
      final preMerge = writePage(read(copyPath()).replaceNode(aBox).insertNode(a));
      File(originalPath()).writeAsStringSync(preMerge);
      await nb.checkFile(copyPath()).timeout(within);
      expect(await entries(), contains(id));
      final c = nb.current!;
      final shown = c.page.node(baseBox.id)! as BoxRecord;
      final bRecord = shown.conflicts.firstWhere((k) => k.node != cV.toRaw());
      c.resolveKeepBoth(baseBox.id, conflict: shown.conflicts.firstWhere((k) => k.node == cV.toRaw()));
      await nb.flush();
      c.resolveKeepMine(baseBox.id, conflict: bRecord); // B is settled; C was nested in it
      await nb.flush();
      await nb.createPage();
      File(originalPath()).writeAsStringSync(preMerge); // sync restores the pre-merge original
      await nb.recheckConsumedCopiesForTest();
      await nb.recheckConsumedCopiesForTest();
      expect(
        (await entries()).isNotEmpty || survives(read(originalPath()), cV),
        isTrue,
        reason: 'C is on the page or recorded: the settled parent didn\'t take it with it',
      );
    });

    // N3: the same with an element that doesn't read, and no revert.
    // guard: the red is carried by the core test `heldVersion over a page` N3.
    test('guard: N3: an unreadable nested alternative held on disk: the entry retires, nothing is said to be older', () async {
      await start();
      const future = '{"future":true}';
      final bNode = withConflictEntries(noteBox('theirs B').withId(baseBox.id), [RawJson.trusted(future)]);
      File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(bNode)));
      await nb.checkFile(copyPath()).timeout(within);
      final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
      File(originalPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox).insertNode(a)));
      await nb.checkFile(copyPath()).timeout(within);
      final c = nb.current!;
      final shown = c.page.node(baseBox.id)! as BoxRecord;
      expect(conflictEntries(shown).map((e) => e.text), contains(future), reason: 'the unreadable element reached the page');
      c.resolveKeepMine(baseBox.id, conflict: shown.conflicts.firstWhere((k) => k.node != null));
      await nb.flush();
      await nb.createPage();
      await nb.recheckConsumedCopiesForTest();
      expect(conflictEntries(read(originalPath()).node(baseBox.id)! as BoxRecord).map((e) => e.text), contains(future));
      expect(await entries(), isEmpty, reason: 'held on disk by its bytes: retired on the first re-check');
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
}
