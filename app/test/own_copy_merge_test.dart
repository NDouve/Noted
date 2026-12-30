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
import 'support/marked_file.dart';
import 'support/raw_fields.dart';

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
  String? device;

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
    deviceName: device,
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
    device = null;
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

  // The user's own changes between the merge and the re-check, when sync then
  // puts the pre-merge page back: what they placed, or what is recorded inside a
  // version they settled, is still owed (run 2026-12-29-03, task 2). A is the
  // box, B, C and D are versions recorded on it, X is the box Place both makes.
  // Each runs in one session, and with Noted started again before the revert.
  for (final again in [false, true]) {
    group('owed after a revert${again ? ', Noted started again' : ''}', () {
      // [version] is on the page: shown by a box, or recorded on one at any depth.
      bool survives(NotedPage p, BoxRecord version) => p.nodes.whereType<BoxRecord>().any(
        (b) => b.snapshotText == version.snapshotText || (b.noted['conflicts']?.text.contains(version.toRaw().text) ?? false),
      );

      BoxRecord onScreen() => nb.current!.page.node(baseBox.id)! as BoxRecord;

      // The record of [version] on A, which may have lost a record inside it since.
      BoxConflict recorded(BoxRecord version) =>
          onScreen().conflicts.firstWhere((k) => (readNode(k.node!, fallbackId: '') as BoxRecord).rev == version.rev);

      // Place both of [version] (the only one when null): the box it makes.
      BoxRecord place([BoxRecord? version]) {
        final before = ids(nb.current!.page);
        nb.current!.resolveKeepBoth(baseBox.id, conflict: version == null ? null : recorded(version));
        return nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((b) => !before.contains(b.id));
      }

      void edit(BoxRecord x, String text) =>
          nb.current!.commit(x.id, modules.codecs.codecFor('noted.note')!.decode(doc(text), 1));

      // The copy holds A recording [records] and the page takes them in; the
      // original arrives without them (and without A, when [bare] is false) and
      // is merged, so the mark exists. Returns the original as it was.
      Future<String> mergedWith(List<BoxConflict> records, {bool bare = true}) async {
        File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox.withConflicts(records))));
        await nb.checkFile(copyPath()).timeout(within);
        final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
        final page = bare ? read(copyPath()).replaceNode(baseBox) : read(copyPath()).removeNode(baseBox.id);
        final preMerge = writePage(page.insertNode(a));
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(copyPath()).timeout(within);
        expect(nb.pageFileForTest(id), originalPath());
        expect(await entries(), contains(id), reason: 'the copy is kept in recovery, with its mark');
        return preMerge;
      }

      Future<void> startAgain() async {
        await nb.flush();
        await nb.prepareToExit();
        nb.dispose();
        nb = make(PageStore(dir));
        await nb.load();
      }

      // Saves and leaves the page, and starts Noted again when this group does.
      Future<void> leave() async {
        await nb.flush();
        await nb.createPage();
        if (!again) return;
        await startAgain();
        if (nb.currentId == id) await nb.createPage();
      }

      // [leave], then puts [preMerge] back; then two re-checks. Returns the page
      // file.
      Future<NotedPage> putBack(String preMerge) async {
        await leave();
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.recheckConsumedCopiesForTest();
        await nb.recheckConsumedCopiesForTest();
        return read(originalPath());
      }

      // The entry stays, parked without a timer until something changes.
      bool waits() => nb.stuckStateForTest(id).contains('parked=true unparked=false waiting=true');

      BoxRecord version(String text, double y) => noteBox(text, at: Bounds(10, y, 200, 40));
      BoxConflict record(BoxRecord v, [int at = 1]) => BoxConflict.other(node: v.toRaw(), at: at);

      // Codex 2026-12-17 run-diff-2 R-2: Place both strips the box's codes, and
      // that is a new version, as an edit before the first save is.
      test('Place both of an AI box with a code, edited once before the save: B is on the page or recorded', () async {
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
        final b = commitBox(baseBox, codec, withText(dataOf(baseBox), 'theirs'));
        final preMerge = await mergedWith([record(b)]);
        final c = nb.current!;
        final x = place();
        expect(c.editBox(x.id, withText(dataOf(x), 'placed, edited once')), isNotNull);
        expect(survives(await putBack(preMerge), b), isTrue);
      });

      test('Place both B, edited once before the save: B is on the page or recorded', () async {
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        edit(place(), 'placed, edited once');
        expect(survives(await putBack(preMerge), b), isTrue);
      });

      test('B1b: Place both C, edited twice, deleted, Undo, then Keep mine against B: C is owed, B is settled', () async {
        await start();
        final cV = version('theirs C', 900), bV = version('theirs B', 1000);
        final preMerge = await mergedWith([record(cV), record(bV, 2)]);
        final c = nb.current!;
        final x = place(cV);
        edit(x, 'X edit 1');
        edit(x, 'X edit 2');
        c.delete(x.id);
        c.undo();
        expect(c.page.node(x.id), isNotNull);
        c.resolveKeepMine(baseBox.id, conflict: recorded(bV));
        final disk = await putBack(preMerge);
        expect(survives(disk, cV), isTrue, reason: 'the placed C is gone with the revert');
        expect(survives(disk, bV), isFalse, reason: 'B was settled');
      });

      // Codex 2026-12-18 design-review-3 R-1.
      test('design-review-3 R-1: Place both B, save, delete A, save: B is on the page or recorded', () async {
        await start();
        final bV = version('theirs B', 900);
        final preMerge = await mergedWith([record(bV)], bare: false);
        place();
        await nb.flush(); // A no longer records B in the file
        nb.current!.delete(baseBox.id);
        final disk = await putBack(preMerge);
        expect(survives(disk, bV), isTrue);
        final showsA = disk.nodes.whereType<BoxRecord>().any((x) => x.rev == baseBox.rev || (x.noted['conflicts']?.text.contains(baseBox.rev!) ?? false));
        expect(showsA, isFalse, reason: 'the user deleted A: no box shows it, and none records it');
      });

      // Codex 2026-12-29 discovery-2 R-1: the older page has X and lacks A.
      for (final move in [false, true]) {
        test('discovery-2 R-1: B is in X, A and C are on neither page nor box${move ? ', after a move' : ''}: A and C are back', () async {
          device = 'This PC';
          await start();
          final bV = version('theirs B', 900), cV = version('theirs C', 1000);
          final preMerge = await mergedWith([record(bV), record(cV, 2)], bare: false);
          final x = place(bV);
          await leave();
          var path = originalPath();
          if (move) {
            final extraDir = await Directory('${dir.path}-extra').create();
            addTearDown(() => deleteTestFolder(extraDir));
            expect(await nb.moveToFolder(id, extraDir.path), isTrue);
            path = '${extraDir.path}$sep$id.canvas';
          }
          File(path).writeAsStringSync(writePage(readPage(preMerge).insertNode(x)));
          await nb.recheckConsumedCopiesForTest();
          final disk = read(path);
          expect(disk.node(baseBox.id), isNotNull);
          expect(survives(disk, baseBox), isTrue);
          expect(survives(disk, cV), isTrue);
          await nb.recheckConsumedCopiesForTest();
          expect(await entries(), isEmpty);
        });
      }

      test('discovery-2 R-1: Place both B, A still records C, the page unchanged: the entry goes, nothing is asked', () async {
        device = 'This PC';
        await start();
        final bV = version('theirs B', 900), cV = version('theirs C', 1000);
        await mergedWith([record(bV), record(cV, 2)]);
        place(bV);
        await leave();
        final before = File(originalPath()).readAsStringSync();
        await nb.recheckConsumedCopiesForTest();
        expect(File(originalPath()).readAsStringSync(), before);
        expect(await entries(), isEmpty);
      });

      test('discovery-2 R-3: Place both B, A deleted, then X deleted${again ? ' after the restart' : ''}, put back: nothing returns', () async {
        device = 'This PC';
        await start();
        final bV = version('theirs B', 900);
        final preMerge = await mergedWith([record(bV)], bare: false);
        final x = place();
        nb.current!.delete(baseBox.id);
        await nb.flush();
        if (again) {
          await startAgain();
          if (nb.currentId != id) await nb.open(id);
        }
        nb.current!.delete(x.id);
        final disk = await putBack(preMerge);
        expect(disk.node(baseBox.id), isNull);
        expect(survives(disk, bV), isFalse);
        expect(await entries(), isEmpty);
      });

      // Codex 2026-12-29 discovery-2 R-4: the copy brings D in whole.
      for (final kind in ['noted.drawing', 'noted.note']) {
        test('discovery-2 R-4: an unrelated note deleted${again ? ' after the restart' : ''}, then the older page without D ($kind): D is back', () async {
          device = 'This PC';
          await start();
          final d = createBox(modules.codecs.codecFor(kind)!, const Bounds(10, 900, 200, 100));
          File(copyPath()).writeAsStringSync(writePage(read(copyPath()).insertNode(d)));
          await nb.checkFile(copyPath()).timeout(within);
          final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
          final preMerge = writePage(read(copyPath()).removeNode(d.id).insertNode(a));
          File(originalPath()).writeAsStringSync(preMerge);
          await nb.checkFile(copyPath()).timeout(within);
          expect(await entries(), contains(id));
          final x = type('unrelated');
          await nb.flush();
          if (again) {
            await startAgain();
            if (nb.currentId != id) await nb.open(id);
          }
          nb.current!.delete(x.id);
          final disk = await putBack(preMerge);
          expect(waits(), isFalse, reason: nb.stuckStateForTest(id));
          expect(disk.node(d.id), isNotNull);
        });
      }

      test('rule 9: Place both B, delete A, one save: B is on the page or recorded', () async {
        await start();
        final bV = version('theirs B', 900);
        final preMerge = await mergedWith([record(bV)]);
        place();
        nb.current!.delete(baseBox.id);
        expect(survives(await putBack(preMerge), bV), isTrue);
      });

      test('RB-1: Place both B, delete A, save, Undo of the delete, save: A and B are on the page or recorded', () async {
        await start();
        final bV = version('theirs B', 900);
        final preMerge = await mergedWith([record(bV)], bare: false);
        final c = nb.current!;
        place();
        c.delete(baseBox.id);
        await nb.flush();
        c.undo();
        expect(c.page.node(baseBox.id), isNotNull);
        final disk = await putBack(preMerge);
        expect(disk.node(baseBox.id), isNotNull, reason: 'A is back');
        expect(survives(disk, bV), isTrue, reason: 'B too');
      });

      test('R-4: Keep mine against B with an unrelated unsaved note: B stays settled and the entry goes', () async {
        await start();
        final bV = version('theirs B', 900);
        final preMerge = await mergedWith([record(bV)]);
        type('unrelated');
        nb.current!.resolveKeepMine(baseBox.id);
        final disk = await putBack(preMerge);
        expect(survives(disk, bV), isFalse);
        expect(await entries(), isEmpty);
      });

      // Codex 2026-12-18 design-review-2 R-2: two settled versions above D.
      test('DR2 R-2: Place both D, Keep mine against C and B, which record it: D is owed, C and B are settled', () async {
        await start();
        final dV = version('theirs D', 900);
        final cV = version('theirs C', 950).withConflicts([record(dV)]);
        final bV = version('theirs B', 1000).withConflicts([record(cV)]);
        final preMerge = await mergedWith([record(dV), record(cV, 2), record(bV, 3)]);
        final c = nb.current!;
        place(dV);
        await nb.flush();
        c.resolveKeepMine(baseBox.id, conflict: recorded(cV));
        await nb.flush();
        c.resolveKeepMine(baseBox.id, conflict: onScreen().conflicts.single);
        await nb.flush();
        expect(onScreen().conflicts, isEmpty);
        final disk = await putBack(preMerge);
        expect(survives(disk, dV), isTrue);
        expect((disk.node(baseBox.id)! as BoxRecord).conflicts.map((k) => k.node), isNot(contains(cV.toRaw())));
        expect((disk.node(baseBox.id)! as BoxRecord).conflicts.map((k) => k.node), isNot(contains(bV.toRaw())));
      });

      // Codex 2026-12-17 run-diff-7 R-1: the settled B records C, which was placed.
      test('run-diff-7 R-1: Place both C, save, Keep mine against B, which records it: C is owed', () async {
        late BoxRecord cV;
        await start(
          makeBase: () {
            cV = version('theirs C', 900);
            return noteBox('theirs B').withConflicts([record(cV)]);
          },
        );
        final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
        final preMerge = writePage(read(copyPath()).replaceNode(noteBox('A').withId(baseBox.id)).insertNode(a));
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(copyPath()).timeout(within);
        expect(await entries(), contains(id));
        final c = nb.current!;
        final b = onScreen().conflicts.firstWhere((k) => k.node != cV.toRaw());
        place(cV);
        await nb.flush();
        c.resolveKeepMine(baseBox.id, conflict: b);
        expect(survives(await putBack(preMerge), cV), isTrue);
      });

      // What the re-check makes of each thing the user can do with A and its
      // recorded B, with the page as this app saved it, and with the page from
      // before the merge put back by sync. 'there' and 'gone' are about B;
      // 'waits': the entry stays and is looked at again at the next change.
      final actions = <String, ({Future<void> Function(BoxRecord b) act, String same, String reverted})>{
        'nothing': (act: (_) async {}, same: 'there, retired', reverted: 'there, retired'),
        'Place both': (act: (_) async => place(), same: 'there, retired', reverted: 'there, retired'),
        'Place both, edited once': (act: (_) async => edit(place(), 'X 1'), same: 'gone, retired', reverted: 'there, retired'),
        'Place both, edited twice': (
          act: (_) async {
            final x = place();
            edit(x, 'X 1');
            edit(x, 'X 2');
          },
          same: 'gone, retired',
          reverted: 'there, retired',
        ),
        'Place both, X deleted before the save': (act: (_) async => nb.current!.delete(place().id), same: 'gone, retired', reverted: 'gone, retired'),
        'Place both, edited twice, saved, X deleted': (
          act: (_) async {
            final x = place();
            edit(x, 'X 1');
            edit(x, 'X 2');
            await nb.flush();
            nb.current!.delete(x.id);
          },
          same: 'gone, retired',
          reverted: 'gone, retired',
        ),
        'Place both, X deleted, saved, Undo': (
          act: (_) async {
            nb.current!.delete(place().id);
            await nb.flush();
            nb.current!.undo();
          },
          same: 'there, retired',
          reverted: 'there, retired',
        ),
        'Place both, A deleted': (
          act: (_) async {
            place();
            nb.current!.delete(baseBox.id);
          },
          same: 'there, retired',
          reverted: 'there, retired',
        ),
        'Place both, edited twice, A deleted': (
          act: (_) async {
            final x = place();
            edit(x, 'X 1');
            edit(x, 'X 2');
            nb.current!.delete(baseBox.id);
          },
          same: 'gone, retired',
          reverted: 'there, retired',
        ),
        'Place both, A and X deleted': (
          act: (_) async {
            final x = place();
            nb.current!.delete(baseBox.id);
            nb.current!.delete(x.id);
          },
          same: 'gone, retired',
          reverted: 'gone, retired',
        ),
        'A deleted': (act: (_) async => nb.current!.delete(baseBox.id), same: 'gone, retired', reverted: 'gone, retired'),
        'A deleted, saved, Undo': (
          act: (_) async {
            nb.current!.delete(baseBox.id);
            await nb.flush();
            nb.current!.undo();
          },
          same: 'there, retired',
          reverted: 'there, retired',
        ),
        'Keep mine': (act: (_) async => nb.current!.resolveKeepMine(baseBox.id), same: 'gone, retired', reverted: 'gone, retired'),
        'Keep theirs': (act: (_) async => nb.current!.resolveKeepTheirs(baseBox.id), same: 'there, retired', reverted: 'there, retired'),
        'a merged result': (
          act: (_) async => expect(
            nb.current!.resolveWithData(
              baseBox.id,
              modules.codecs.codecFor('noted.note')!.decode(doc('both, merged'), 1),
              source: MergeSource.ofConflicted(onScreen()),
            ),
            isTrue,
          ),
          same: 'there, retired',
          reverted: 'there, retired',
        ),
        'Place both, Undo': (
          act: (_) async {
            place();
            nb.current!.undo();
          },
          same: 'there, retired',
          reverted: 'there, retired',
        ),
        'A edited': (act: (_) async => edit(onScreen(), 'A 1'), same: 'there, retired', reverted: 'there, retired'),
        'a new note': (act: (_) async => type('unrelated'), same: 'there, retired', reverted: 'there, retired'),
        'A deleted, a new note': (
          act: (_) async {
            nb.current!.delete(baseBox.id);
            type('unrelated');
          },
          same: 'gone, retired',
          reverted: 'gone, retired',
        ),
      };
      // After a restart the page alone can't say whether X came from B.
      const undecided = {'Place both, edited twice', 'Place both, edited twice, A deleted'};
      // The re-check asks these again though nothing changed (as before this task).
      const askedAgain = {'Keep theirs', 'a merged result'};
      actions.forEach((name, row) {
        for (final reverted in [false, true]) {
          final want = reverted
              ? row.reverted
              : again && undecided.contains(name)
              ? 'gone, waits'
              : row.same;
          test('$name, ${reverted ? 'put back' : 'the page unchanged'}: B is $want', () async {
            device = 'This PC'; // as the app, so an edit stamps its time
            await start();
            final b = version('theirs B', 900);
            final preMerge = await mergedWith([record(b)]);
            await row.act(b);
            await leave();
            if (reverted) File(originalPath()).writeAsStringSync(preMerge);
            final before = File(originalPath()).readAsStringSync();
            await nb.recheckConsumedCopiesForTest();
            await nb.recheckConsumedCopiesForTest();
            final after = File(originalPath()).readAsStringSync();
            final kept = (await entries()).contains(id);
            final got = '${survives(readPage(after), b) ? 'there' : 'gone'}, ${waits() ? 'waits' : kept ? 'kept' : 'retired'}';
            expect(got, want);
            if (!reverted && !askedAgain.contains(name)) expect(after, before, reason: 'nothing is added or asked');
            expect(nb.recoveryProblems, isEmpty, reason: 'nothing is listed');
          });
        }
      });

      // The page open again, after a restart in the middle of what the user does.
      Future<void> restartAndOpen() async {
        await startAgain();
        if (nb.currentId != id) await nb.open(id);
      }

      BoxRecord editedTwice(BoxRecord x) {
        edit(x, 'X 1');
        edit(x, 'X 2');
        return nb.current!.page.node(x.id)! as BoxRecord;
      }

      test('discovery-2 R-1: Place both B, edited twice, A gone from the page by another PC: A is back${again ? ', the entry waits' : ''}', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        await mergedWith([record(b)]);
        final x = editedTwice(place());
        await leave();
        File(originalPath()).writeAsStringSync(writePage(read(originalPath()).removeNode(baseBox.id)));
        await nb.recheckConsumedCopiesForTest();
        final disk = read(originalPath());
        expect(disk.node(baseBox.id), isNotNull);
        expect(disk.node(x.id)?.toRaw(), x.toRaw());
        expect(survives(disk, b), isFalse, reason: 'X holds it');
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), again, reason: nb.stuckStateForTest(id));
        expect((await entries()).contains(id), again);
      });

      test('the older page put back twice: B is there each time', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        editedTwice(place());
        await leave();
        for (var round = 0; round < 2; round++) {
          File(originalPath()).writeAsStringSync(preMerge);
          await nb.recheckConsumedCopiesForTest();
          expect(survives(read(originalPath()), b), isTrue, reason: 'round $round');
        }
        await nb.recheckConsumedCopiesForTest();
        expect(await entries(), isEmpty);
      });

      // Lane ready-13, B1a and B1c.
      test('B1a: Place both C, edited twice, before the original arrives: C is owed', () async {
        device = 'This PC';
        await start();
        final cV = version('theirs C', 900);
        File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox.withConflicts([record(cV)]))));
        await nb.checkFile(copyPath()).timeout(within);
        editedTwice(place());
        final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
        final preMerge = writePage(read(copyPath()).replaceNode(baseBox).insertNode(a));
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(copyPath()).timeout(within);
        expect(await entries(), contains(id));
        expect(survives(await putBack(preMerge), cV), isTrue);
      });

      test('B1c: Place both C, edited twice, a restart, Keep mine against B: C is owed, B is settled', () async {
        device = 'This PC';
        await start();
        final cV = version('theirs C', 900), bV = version('theirs B', 1000);
        final preMerge = await mergedWith([record(cV), record(bV, 2)]);
        editedTwice(place(cV));
        await restartAndOpen();
        nb.current!.resolveKeepMine(baseBox.id, conflict: recorded(bV));
        final disk = await putBack(preMerge);
        expect(survives(disk, cV), isTrue);
        expect(survives(disk, bV), isFalse);
      });

      // Lane ready-13, N3: here the merge itself is refused, so no mark can owe it.
      if (!again) {
        test('N3: a copy whose A records a version this build can not read is not merged, and stays', () async {
          await start();
          final b = withRawRecords(noteBox('theirs B').withId(baseBox.id), '[$newerRecord]');
          File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(b)));
          await nb.checkFile(copyPath()).timeout(within);
          final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
          final original = writePage(read(copyPath()).replaceNode(baseBox).insertNode(a));
          File(originalPath()).writeAsStringSync(original);
          await nb.checkFile(copyPath()).timeout(within);
          expectNotMerged(a);
          expect(File(originalPath()).readAsStringSync(), original);
          expect(rawRecords(File(copyPath()), baseBox.id), contains(newerRecord));
          expect(nb.consumedCopiesForTest, isEmpty);
        });
      }
      for (final what in ['A', 'X']) {
        for (final reverted in [false, true]) {
          test('Place both, edited twice, a restart, $what deleted, ${reverted ? 'put back' : 'the page unchanged'}: ${reverted && what == 'A' ? 'B is there' : 'the entry waits'}', () async {
            device = 'This PC';
            await start();
            final b = version('theirs B', 900);
            final preMerge = await mergedWith([record(b)]);
            final x = editedTwice(place());
            await restartAndOpen();
            nb.current!.delete(what == 'A' ? baseBox.id : x.id);
            await leave();
            if (reverted) File(originalPath()).writeAsStringSync(preMerge);
            final before = File(originalPath()).readAsStringSync();
            await nb.recheckConsumedCopiesForTest();
            if (reverted && what == 'A') {
              expect(survives(read(originalPath()), b), isTrue);
            } else {
              expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
              expect(await entries(), contains(id));
              expect(File(originalPath()).readAsStringSync(), before);
            }
            expect(nb.recoveryProblems, isEmpty);
          });
        }
      }

      test('the copy\'s own version of A, recorded by the merge and placed: it is owed', () async {
        device = 'This PC';
        await start();
        final codec = modules.codecs.codecFor('noted.note')!;
        final inCopy = commitBox(baseBox, codec, codec.decode(doc('A in the copy'), 1));
        final other = commitBox(baseBox, codec, codec.decode(doc('A in the original'), 1));
        File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(inCopy)));
        await nb.checkFile(copyPath()).timeout(within);
        final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
        final preMerge = writePage(read(copyPath()).replaceNode(other).insertNode(a));
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(copyPath()).timeout(within);
        expect(onScreen().conflicts, hasLength(1));
        final placed = place();
        expect({onScreen().snapshotText, placed.snapshotText}, {'A in the copy', 'A in the original'});
        editedTwice(placed);
        final disk = await putBack(preMerge);
        bool holds(String text) => disk.nodes.whereType<BoxRecord>().any(
          (b) => b.snapshotText == text || (b.noted['conflicts']?.text.contains(text) ?? false),
        );
        expect(holds('A in the copy'), isTrue);
        expect(holds('A in the original'), isTrue);
      });

      // Only a note edited since the merge may be the box B was placed in.
      test('nothing settled, a note this PC made before the merge, put back: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        File(copyPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(baseBox.withConflicts([record(b)]))));
        await nb.checkFile(copyPath()).timeout(within);
        final codec = modules.codecs.codecFor('noted.note')!;
        final mine = commitBox(
          createBox(codec, const Bounds(400, 10, 200, 40)),
          codec,
          codec.decode(doc('made after the copy, before the merge'), 1),
          device: device,
          at: DateTime.now().subtract(const Duration(seconds: 1)).millisecondsSinceEpoch,
        );
        final preMerge = writePage(read(copyPath()).replaceNode(baseBox).insertNode(mine));
        File(copyPath()).setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(copyPath()).timeout(within);
        expect(await entries(), contains(id));
        expect(survives(await putBack(preMerge), b), isTrue);
      });

      test('put back, then another note made there by another PC before the re-check: B is ${again ? 'kept in the entry, which waits' : 'there'}', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        await leave();
        final codec = modules.codecs.codecFor('noted.note')!;
        final later = commitBox(
          createBox(codec, const Bounds(800, 10, 200, 40)),
          codec,
          codec.decode(doc('made on the older page'), 1),
          device: 'Another PC',
          at: DateTime.now().millisecondsSinceEpoch,
        );
        File(originalPath()).writeAsStringSync(writePage(readPage(preMerge).insertNode(later)));
        await nb.recheckConsumedCopiesForTest();
        if (again) {
          expect(waits(), isTrue);
          expect((await nb.recoveryStoreForTest!.list()).entries.single.pageText, contains('theirs B'));
        } else {
          expect(survives(read(originalPath()), b), isTrue);
        }
      });

      test('moved to another folder after Place both, edited twice, A deleted; put back there: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        editedTwice(place());
        nb.current!.delete(baseBox.id);
        await leave();
        final extraDir = await Directory('${dir.path}-extra').create();
        addTearDown(() => deleteTestFolder(extraDir));
        expect(await nb.moveToFolder(id, extraDir.path), isTrue);
        expect(nb.consumedCopiesForTest, hasLength(1), reason: 'the mark moved with the entry');
        final moved = File('${extraDir.path}$sep$id.canvas')..writeAsStringSync(preMerge);
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(moved.path), b), isTrue);
      });

      test('the page deleted and brought back after Place both, edited twice; put back: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        editedTwice(place());
        await leave();
        await nb.undoDelete(await nb.delete(id));
        if (nb.currentId == id) await nb.createPage();
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(originalPath()), b), isTrue);
      });

      // A box sealed or encrypted since, which arrives with the page's file
      // (nothing in the app seals or encrypts a box that is there).
      BoxRecord sealed(BoxRecord x) => x.withSeal(BoxSeal(rev: x.rev, at: 1, by: 'steward'));
      BoxRecord encrypted(BoxRecord x) => BoxRecord.create(
        id: x.id,
        typeId: 'noted.encrypted',
        dataVersion: 1,
        bounds: const Bounds(10, 900, 200, 40),
        data: RawJson.encode({'v': 1}),
        snapshotText: 'Encrypted box',
        rev: x.rev!,
      ).withContent(
        data: RawJson.encode({'v': 1, 'sealed': true}),
        dataVersion: 1,
        snapshotText: 'Encrypted box',
        newRev: 'encrypted-rev',
        device: 'Another PC',
        at: DateTime.now().millisecondsSinceEpoch,
      );
      final changes = <String, ({bool x, BoxRecord Function(BoxRecord) to})>{
        'A sealed': (x: false, to: sealed),
        'X sealed': (x: true, to: sealed),
        'A encrypted': (x: false, to: encrypted),
        'X encrypted': (x: true, to: encrypted),
      };
      changes.forEach((name, change) {
        for (final edits in [0, 2]) {
          for (final reverted in [false, true]) {
            // An encrypted A can't be shown to hold what B revokes, so B is
            // asked again though the page is unchanged (0249, as before this task).
            final askedAgain = name == 'A encrypted';
            final shows = edits == 0 && name != 'X encrypted' || askedAgain; // X, as it was placed, or A's record
            final want = reverted || shows
                ? 'there, retired'
                : again || name == 'X encrypted' // changed outside: X only may hold B
                ? 'gone, waits'
                : 'gone, retired';
            test('Place both${edits == 0 ? '' : ', edited twice'}, $name, ${reverted ? 'put back' : 'the page unchanged'}: B is $want', () async {
              device = 'This PC';
              await start();
              final b = version('theirs B', 900);
              final preMerge = await mergedWith([record(b)]);
              final x = place();
              if (edits > 0) editedTwice(x);
              await nb.flush();
              final page = read(originalPath());
              final box = page.node(change.x ? x.id : baseBox.id)! as BoxRecord;
              File(originalPath()).writeAsStringSync(writePage(page.replaceNode(change.to(box))));
              await nb.checkFile(originalPath());
              final shown = nb.current!.page.node(box.id)! as BoxRecord;
              expect(shown.isSealed || isEncryptedBox(shown), isTrue);
              await leave();
              if (reverted) File(originalPath()).writeAsStringSync(preMerge);
              final before = File(originalPath()).readAsStringSync();
              await nb.recheckConsumedCopiesForTest();
              await nb.recheckConsumedCopiesForTest();
              final after = File(originalPath()).readAsStringSync();
              final kept = (await entries()).contains(id);
              final got = '${survives(readPage(after), b) ? 'there' : 'gone'}, ${waits() ? 'waits' : kept ? 'kept' : 'retired'}';
              expect(got, want);
              expect(after != before, reverted || askedAgain, reason: 'the page is written only when B is asked for');
              expect(nb.recoveryProblems, isEmpty);
            });
          }
        }
      });

      // Codex 2026-12-29 verification-4. [x] as another PC wrote it, or as a
      // file that doesn't fit its revision ([rev]) has it.
      BoxRecord changedOutside(BoxRecord x, {String? rev, int? at}) {
        final codec = modules.codecs.codecFor('noted.note')!;
        final time = at ?? DateTime.now().millisecondsSinceEpoch;
        final next = commitBox(x, codec, codec.decode(doc('changed outside'), 1), device: 'Another PC', at: time);
        return rev == null
            ? next
            : x.withContent(
                data: next.data!,
                dataVersion: 1,
                snapshotText: next.snapshotText,
                newRev: rev,
                device: 'Another PC',
                at: time,
              );
      }

      // Leaves the page, and has a change of it that says nothing about B seen
      // with X there first, in this process and, with [move], in another folder.
      // Returns the page's file.
      Future<File> leaveKnown({bool move = false}) async {
        if (again) await restartAndOpen();
        type('unrelated');
        await nb.flush();
        await nb.createPage();
        if (!move) return File(originalPath());
        final extraDir = await Directory('${dir.path}-extra').create();
        addTearDown(() => deleteTestFolder(extraDir));
        expect(await nb.moveToFolder(id, extraDir.path), isTrue);
        await nb.open(id);
        type('unrelated 2');
        await nb.flush();
        await nb.createPage();
        return File('${extraDir.path}$sep$id.canvas');
      }

      for (final move in [false, true]) {
        final where = move ? ', after a move' : '';
        for (final what in ['the same revision', 'another revision', 'another type']) {
          test('verification R-1: Place both B, an unrelated edit, then X replaced ($what)$where: B is there', () async {
            device = 'This PC';
            await start();
            final b = version('theirs B', 900);
            await mergedWith([record(b)]);
            final x = place();
            final file = await leaveKnown(move: move);
            final page = read(file.path);
            final on = page.node(x.id)! as BoxRecord;
            final old = DateTime.utc(2026).millisecondsSinceEpoch;
            final to = switch (what) {
              'the same revision' => changedOutside(on, rev: on.rev, at: old),
              'another type' => createBox(modules.codecs.codecFor('noted.drawing')!, on.bounds).withId(on.id),
              _ => changedOutside(changedOutside(on, at: old), at: old),
            };
            file.writeAsStringSync(writePage(page.replaceNode(to)));
            await nb.recheckConsumedCopiesForTest();
            expect(survives(read(file.path), b), isTrue);
          });
        }

        test('verification R-1: Place both B, an unrelated edit, then X edited once by another PC$where: the entry goes, nothing is asked', () async {
          device = 'This PC';
          await start();
          final b = version('theirs B', 900);
          await mergedWith([record(b)]);
          final x = place();
          final file = await leaveKnown(move: move);
          final page = read(file.path);
          file.writeAsStringSync(writePage(page.replaceNode(changedOutside(page.node(x.id)! as BoxRecord))));
          final before = file.readAsStringSync();
          await nb.recheckConsumedCopiesForTest();
          expect(file.readAsStringSync(), before);
          expect(await entries(), isEmpty);
        });

        test('verification R-1: Place both B, edited here, then X replaced by another PC$where: the entry waits', () async {
          device = 'This PC';
          await start();
          final b = version('theirs B', 900);
          await mergedWith([record(b)]);
          final x = place();
          if (again) await restartAndOpen();
          editedTwice(x);
          await nb.flush();
          await nb.createPage();
          var file = File(originalPath());
          if (move) {
            final extraDir = await Directory('${dir.path}-extra').create();
            addTearDown(() => deleteTestFolder(extraDir));
            expect(await nb.moveToFolder(id, extraDir.path), isTrue);
            file = File('${extraDir.path}$sep$id.canvas');
          }
          final page = read(file.path);
          file.writeAsStringSync(writePage(page.replaceNode(changedOutside(page.node(x.id)! as BoxRecord))));
          final before = file.readAsStringSync();
          await nb.recheckConsumedCopiesForTest();
          expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
          expect((await nb.recoveryStoreForTest!.list()).entries.single.pageText, contains('theirs B'));
          expect(file.readAsStringSync(), before);
        });
      }

      test('verification R-1: X replaced under the open page (another type), then deleted here: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        await mergedWith([record(b)]);
        final x = place();
        await nb.flush();
        if (again) await restartAndOpen();
        type('unrelated');
        await nb.flush();
        final page = read(originalPath());
        final to = createBox(modules.codecs.codecFor('noted.drawing')!, x.bounds).withId(x.id);
        File(originalPath()).writeAsStringSync(writePage(page.replaceNode(to)));
        await nb.checkFile(originalPath());
        expect((nb.current!.page.node(x.id)! as BoxRecord).typeId, 'noted.drawing');
        nb.current!.delete(x.id);
        await nb.flush();
        await nb.createPage();
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(originalPath()), b), isTrue);
      });

      for (final chosen in [true, false]) {
        for (final edits in [0, 2]) {
          for (final reverted in [true, false]) {
            test('verification R-2: Place both B${edits == 0 ? '' : ', edited twice'}, then ${chosen ? 'Delete it' : 'A deleted'}, ${reverted ? 'put back' : 'the page unchanged'}: A stays deleted', () async {
              device = 'This PC';
              await start();
              final b = version('theirs B', 900);
              final deletion = BoxConflict.deleted(at: 5);
              final preMerge = await mergedWith([record(b), deletion], bare: false);
              final x = place(b);
              if (edits > 0) editedTwice(x);
              await nb.flush();
              expect(onScreen().conflicts, [deletion]);
              chosen ? nb.current!.resolveDelete(baseBox.id) : nb.current!.delete(baseBox.id);
              expect(nb.current!.page.node(baseBox.id), isNull);
              await leave();
              if (reverted) File(originalPath()).writeAsStringSync(preMerge);
              await nb.recheckConsumedCopiesForTest();
              final disk = read(originalPath());
              expect(disk.nodes.whereType<BoxRecord>().any((n) => n.snapshotText == 'base'), isFalse, reason: 'A is back');
              expect(disk.nodes.whereType<BoxRecord>().any((n) => n.isConflicted), isFalse);
              expect(survives(disk, b), reverted || edits == 0);
            });
          }
        }
      }

      test('verification R-2: Place both B, Delete it, saved, Undo, put back: A is back with its deletion, and B', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final deletion = BoxConflict.deleted(at: 5);
        final preMerge = await mergedWith([record(b), deletion], bare: false);
        place(b);
        await nb.flush();
        nb.current!.resolveDelete(baseBox.id);
        await nb.flush();
        nb.current!.undo();
        final disk = await putBack(preMerge);
        expect((disk.node(baseBox.id) as BoxRecord?)?.conflicts, contains(deletion));
        expect(survives(disk, b), isTrue);
      });
      if (!again) return;

      // Note A records B, drawing D records E; B is placed in X and edited twice,
      // then X deleted, each before a start of Noted.
      for (final read1 in [true, false]) {
        test('verification R-3: X deleted, D on the older page without E, ${read1 ? 'after a look at the page as it was: E is there' : 'before Noted started again: E is kept in the entry until a page has it'}', () async {
          device = 'This PC';
          await start();
          final codec = modules.codecs.codecFor('noted.drawing')!;
          final d = createBox(codec, const Bounds(10, 700, 200, 100));
          final e = createBox(codec, const Bounds(10, 800, 222, 111));
          final b = version('theirs B', 900);
          final recording = read(copyPath()).replaceNode(baseBox.withConflicts([record(b)]));
          File(copyPath()).writeAsStringSync(writePage(recording.insertNode(d.withConflicts([record(e)]))));
          await nb.checkFile(copyPath()).timeout(within);
          final a = noteBox('only in the original', at: const Bounds(400, 10, 200, 40));
          File(originalPath()).writeAsStringSync(writePage(read(copyPath()).replaceNode(d).insertNode(a)));
          await nb.checkFile(copyPath()).timeout(within);
          final older = read(originalPath()).replaceNode(baseBox.withConflicts([record(b)])).replaceNode(d);
          final x = editedTwice(place());
          await nb.flush();
          await restartAndOpen();
          nb.current!.delete(x.id);
          await nb.flush();
          await nb.createPage();
          final asItWas = File(originalPath()).readAsStringSync();
          await startAgain();
          if (nb.currentId == id) await nb.createPage();
          bool hasE() => (read(originalPath()).node(d.id)! as BoxRecord).conflicts.any((k) => k.node == e.toRaw());
          if (read1) await nb.recheckConsumedCopiesForTest();
          expect(await entries(), contains(id), reason: 'before the older page');
          File(originalPath()).writeAsStringSync(writePage(older));
          await nb.recheckConsumedCopiesForTest();
          if (read1) {
            expect(hasE(), isTrue, reason: nb.stuckStateForTest(id));
            return;
          }
          expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
          expect(hasE(), isFalse);
          expect((await nb.recoveryStoreForTest!.list()).entries.single.pageText, contains(e.toRaw().text));
          expect(nb.recoveryProblems, isEmpty);
          // The page with E comes: looked at again, by a change of its file.
          File(originalPath()).writeAsStringSync(asItWas);
          await nb.checkFile(originalPath());
          await nb.recheckConsumedCopiesForTest();
          expect(hasE(), isTrue);
        });
      }

      // What this app sees the user do after the restart says nothing about B:
      // only a box that was there before, or comes from outside, may hold it.
      BoxRecord old() => nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((x) => x.snapshotText == 'only in the original');
      final later = <String, Future<void> Function()>{
        'a note made': () async => type('unrelated'),
        'an older note edited': () async => edit(old(), 'edited later'),
        'a note made, edited, deleted and brought back': () async {
          type('unrelated');
          final made = nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((x) => x.snapshotText == 'unrelated');
          edit(made, 'unrelated 2');
          nb.current!.delete(made.id);
          nb.current!.undo();
        },
        'a note made, saved and deleted': () async {
          type('unrelated');
          await nb.flush();
          nb.current!.delete(nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((x) => x.snapshotText == 'unrelated').id);
        },
      };
      later.forEach((name, act) {
        for (final first in [true, false]) {
          for (final saved in [true, false]) {
            test('put back ${first ? 'before' : 'after'} the restart, then $name here, saved ${saved ? 'on the open page' : 'as the page is left'}: B is there', () async {
              device = 'This PC';
              await start();
              final b = version('theirs B', 900);
              final preMerge = await mergedWith([record(b)]);
              editedTwice(place());
              await nb.flush();
              await nb.createPage();
              if (first) File(originalPath()).writeAsStringSync(preMerge);
              await startAgain();
              if (nb.currentId == id) await nb.createPage();
              if (!first) File(originalPath()).writeAsStringSync(preMerge);
              await nb.open(id);
              expect(survives(nb.current!.page, b), isFalse, reason: 'the older page is shown');
              await act();
              if (saved) await nb.flush();
              await nb.createPage(); // an open page isn't re-checked
              await nb.flush();
              await nb.recheckConsumedCopiesForTest();
              expect(waits(), isFalse, reason: nb.stuckStateForTest(id));
              expect(survives(read(originalPath()), b), isTrue);
              await nb.recheckConsumedCopiesForTest();
              expect(await entries(), isEmpty);
            });
          }
        }
      });

      test('put back while the page is open after the restart, then a note made here: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        editedTwice(place());
        await restartAndOpen();
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(originalPath());
        type('unrelated');
        await nb.flush();
        await nb.createPage();
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(originalPath()), b), isTrue);
      });

      // The limit that is left: nothing tells the other note from X.
      test('put back, then another note made, both before the restart: B is kept in the entry, which waits', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        await nb.flush();
        await nb.createPage();
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.open(id);
        type('unrelated');
        await nb.flush();
        await nb.createPage();
        await startAgain();
        if (nb.currentId == id) await nb.createPage();
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
        expect(survives(read(originalPath()), b), isFalse);
        expect((await nb.recoveryStoreForTest!.list()).entries.single.pageText, contains('theirs B'));
        expect(nb.recoveryProblems, isEmpty);
      });

      // X was there when Noted started: it stays one that may hold B.
      final editedAgain = <String, Future<void> Function(BoxRecord x)>{
        'X edited again': (x) async => edit(x, 'X 3'),
        'X edited again, saved, edited again': (x) async {
          edit(x, 'X 3');
          await nb.flush();
          edit(x, 'X 4');
        },
        'X deleted and brought back, then edited': (x) async {
          nb.current!.delete(x.id);
          await nb.flush();
          nb.current!.undo();
          edit(x, 'X 3');
        },
        'X edited again, and a note made': (x) async {
          edit(x, 'X 3');
          type('unrelated');
        },
      };
      editedAgain.forEach((name, act) {
        test('Place both, edited twice, a restart, $name, the page not put back: nothing is added, the entry waits', () async {
          device = 'This PC';
          await start();
          final b = version('theirs B', 900);
          await mergedWith([record(b)]);
          final x = editedTwice(place());
          await restartAndOpen();
          await act(x);
          await nb.flush();
          await nb.createPage();
          final before = File(originalPath()).readAsStringSync();
          for (var i = 0; i < 2; i++) {
            await nb.recheckConsumedCopiesForTest();
            expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
          }
          expect(File(originalPath()).readAsStringSync(), before);
          expect(nb.recoveryProblems, isEmpty);
        });
      });

      test('X edited again after the restart, put back under it, then edited: X still may hold B', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        final x = editedTwice(place());
        await restartAndOpen();
        edit(x, 'X 3');
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(originalPath());
        expect(nb.current!.page.node(x.id), isNotNull, reason: 'an edited box is kept by the merge');
        edit(x, 'X 4');
        await nb.flush();
        await nb.createPage();
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
        expect(survives(read(originalPath()), b), isFalse);
      });

      test('X comes back from outside after the restart, with a note made here before: nothing is added, the entry waits', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        final x = editedTwice(place());
        await nb.flush();
        await nb.createPage();
        final placed = File(originalPath()).readAsStringSync();
        File(originalPath()).writeAsStringSync(preMerge);
        await startAgain();
        await nb.open(id);
        type('unrelated');
        await nb.flush();
        final made = nb.current!.page.nodes.whereType<BoxRecord>().singleWhere((n) => n.snapshotText == 'unrelated');
        File(originalPath()).writeAsStringSync(writePage(readPage(placed).insertNode(made)));
        await nb.checkFile(originalPath());
        expect(nb.current!.page.node(x.id), isNotNull);
        await nb.flush();
        await nb.createPage();
        final before = File(originalPath()).readAsStringSync();
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
        expect(File(originalPath()).readAsStringSync(), before);
      });

      test('put back, a note made here, then moved to another folder: B is there', () async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        await leave();
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.open(id);
        type('unrelated');
        await nb.flush();
        await nb.createPage();
        final extraDir = await Directory('${dir.path}-extra').create();
        addTearDown(() => deleteTestFolder(extraDir));
        expect(await nb.moveToFolder(id, extraDir.path), isTrue);
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read('${extraDir.path}$sep$id.canvas'), b), isTrue);
      });

      // A waiting entry: what has it looked at again, and what ends it.
      Future<(BoxRecord, String)> waiting() async {
        device = 'This PC';
        await start();
        final b = version('theirs B', 900);
        final preMerge = await mergedWith([record(b)]);
        editedTwice(place());
        await leave();
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue, reason: nb.stuckStateForTest(id));
        return (b, preMerge);
      }

      test('waiting: a change of the file, any number of times, has it looked at again; put back, B is there', () async {
        final (b, preMerge) = await waiting();
        for (var i = 0; i < 3; i++) {
          final page = read(originalPath()).insertNode(noteBox('from elsewhere $i', at: Bounds(900, 100.0 * i, 200, 40)));
          File(originalPath()).writeAsStringSync(writePage(page));
          await nb.checkFile(originalPath());
          expect(waits(), isFalse, reason: 'change $i');
          await nb.recheckConsumedCopiesForTest();
          expect(waits(), isTrue, reason: 'still can not tell');
        }
        File(originalPath()).writeAsStringSync(preMerge);
        await nb.checkFile(originalPath());
        expect(waits(), isFalse);
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(originalPath()), b), isTrue);
        await nb.recheckConsumedCopiesForTest();
        expect(await entries(), isEmpty, reason: 'the page holds it: the entry goes');
      });

      test('waiting: the user\'s next change of the page has it looked at again', () async {
        await waiting();
        await nb.open(id);
        type('typed later');
        await nb.flush();
        expect(waits(), isFalse);
      });

      test('waiting: a restart has it looked at again, and it waits again', () async {
        await waiting();
        await startAgain();
        if (nb.currentId == id) await nb.createPage();
        await nb.recoveryStoreForTest!.list();
        expect(waits(), isFalse);
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue);
        expect(await entries(), contains(id));
      });

      test('waiting: moved to another folder, it is looked at again there', () async {
        final (b, preMerge) = await waiting();
        final extraDir = await Directory('${dir.path}-extra').create();
        addTearDown(() => deleteTestFolder(extraDir));
        expect(await nb.moveToFolder(id, extraDir.path), isTrue);
        expect(nb.consumedCopiesForTest.values, [false], reason: 'not parked');
        final moved = File('${extraDir.path}$sep$id.canvas')..writeAsStringSync(preMerge);
        await nb.recheckConsumedCopiesForTest();
        expect(survives(read(moved.path), b), isTrue);
      });

      test('waiting: moved to another folder, it waits there too, also after a restart; the folder away and back has it looked at again', () async {
        await waiting();
        final extraDir = await Directory('${dir.path}-extra').create();
        addTearDown(() => deleteTestFolder(extraDir));
        expect(await nb.moveToFolder(id, extraDir.path), isTrue);
        final before = File('${extraDir.path}$sep$id.canvas').readAsStringSync();
        await startAgain();
        await nb.addStandaloneFolder(extraDir.path);
        if (nb.currentId == id) await nb.createPage();
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue, reason: 'the time of the merge moved with the entry');
        expect(File('${extraDir.path}$sep$id.canvas').readAsStringSync(), before, reason: 'nothing is asked');
        final away = await extraDir.rename('${extraDir.path}-away');
        await nb.checkFolders();
        await away.rename(extraDir.path);
        await nb.checkFolders();
        expect(waits(), isFalse);
        await nb.recheckConsumedCopiesForTest();
        expect(waits(), isTrue);
      });

      test('waiting: a delete Undo can no longer reach ends it without a restart', () async {
        await waiting();
        final d = await nb.delete(id);
        expect(await entries(), contains(id));
        nb.discardDeleted(d);
        for (var i = 0; i < 100 && (await entries()).contains(id); i++) {
          await pumpEventQueue();
        }
        expect(await entries(), isNot(contains(id)));
      });

      test('waiting: the page deleted for good ends it', () async {
        await waiting();
        await nb.delete(id);
        expect(await entries(), contains(id), reason: 'Undo can still bring the page back');
        await startAgain();
        await nb.recheckConsumedCopiesForTest();
        expect(await entries(), isNot(contains(id)));
      });
    });
  }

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
