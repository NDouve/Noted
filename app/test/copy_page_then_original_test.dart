// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Seed 38 of the iCloud reload-equivalence harness (CI run 46839234470, Linux):
// a page whose own file is missing at a scan is shown from a file named as a
// conflict copy of it; then the original arrives. A live notebook must end as a
// reload does: the original is the page, and the copies are merged into it.
// (Design 2026-12-02-01, revision 4, and its parked fixes.)
//
// Pinned: the harness reaches this state through a kill at the publish of a
// page's replace (the page file is aside, the copies are alone), then a sync
// daemon writing the original again. Whether the kill falls in that replace
// depends on timing, which is why only Linux CI hit it.
//
// Labels: P is the page; E the copy-named file it is shown from; C the other
// copy; O its original `<id>.canvas`; A an ordinary file of the same id.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/io_trace.dart';
import 'support/notebook_folder.dart';
import 'support/user_move.dart';

Map<String, Object?> _doc(String text) => {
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

// A store whose saves of the page wait for [stall] while it is set.
class _StallStore extends PageStore {
  _StallStore(super.directory);

  Completer<void>? stall;

  // A closed merge publishes at the original's path: it waits too.
  @override
  Future<ReplaceResult> publishAtIfUnchanged(
    String path,
    NotedPage page,
    String expectedText, {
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
    final s = stall;
    if (s != null) await s.future;
    return super.publishAtIfUnchanged(path, page, expectedText, onPublishStamp: onPublishStamp, expect: expect);
  }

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
    final s = stall;
    if (s != null) await s.future;
    return super.saveIfUnchanged(page, expectedText, onPublishStamp: onPublishStamp, expect: expect);
  }
}

// What a test starts from: page [id] with its own file away, shown from copies.
class _S {
  _S(this.nb, this.id, this.other, this.base, this.inIcloud, this.inRecovered, this.inOrig);

  Notebook nb;
  final String id;
  final String other; // another page, to close P with
  final NotedPage base;
  final BoxRecord inIcloud;
  final BoxRecord inRecovered;
  final BoxRecord inOrig;
  late String e; // the copy-named file P is shown from
  late String c; // the other copy

  String label(String boxId) => boxId == inIcloud.id
      ? 'icloud'
      : boxId == inRecovered.id
      ? 'recovered'
      : boxId == inOrig.id
      ? 'orig'
      : boxId.startsWith('u') ? 'u' : 'base';

  Set<String> labels(NotedPage p) => {
    for (final n in p.nodes)
      if (n is BoxRecord) label(n.id),
  };
}

void main() {
  late Directory root;
  late Directory dir;
  late Directory bdir;
  late Directory rec;
  late ModuleRegistry modules;
  late Directory folder; // where P's files are
  final sep = Platform.pathSeparator;
  final made = <Notebook>[];
  const all = {'icloud', 'recovered', 'orig'};

  Notebook launch({
    PageStore? st,
    Duration leave = const Duration(seconds: 5),
    List<String> readOnly = const [],
  }) {
    final nb = Notebook(
      st ?? PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: rec,
      bindersFile: File('${root.path}${sep}binders.json'),
      backoffFirst: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      copyRetireAfter: const Duration(hours: 1),
      leaveSaveLimit: leave,
      readOnlyRoots: readOnly,
    );
    made.add(nb);
    return nb;
  }

  void kill(Notebook nb) {
    if (made.remove(nb)) nb.dispose();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_cpo');
    dir = await Directory('${root.path}${sep}pages').create();
    bdir = await Directory('${root.path}${sep}binder').create();
    folder = dir;
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
  });

  tearDown(() async {
    for (final n in made) {
      n.dispose();
    }
    made.clear();
    listOrderForTest = null;
    await deleteTestFolder(root);
  });

  BoxRecord box(String text, double y, {String? id}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(
      createBox(codec, Bounds(10, y, 200, 40)),
      codec,
      codec.decode(_doc(text), 1),
    );
    return id == null ? b : b.withId(id);
  }

  String pathOf(String name) => '${folder.path}$sep$name';
  NotedPage read(String name) =>
      readPage(File(pathOf(name)).readAsStringSync());
  NotedPage readAt(String path) => readPage(File(path).readAsStringSync());
  String norm(String p) {
    final s = File(p).absolute.path.replaceAll(r'\', '/');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  bool same(String? a, String b) => a != null && norm(a) == norm(b);
  String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;

  // The state a crash in the page's replace leaves: no file of its own name,
  // and two copies of it. [binder] puts the page in a binder; [open] opens it.
  Future<_S> begin({
    bool open = false,
    bool binder = false,
    Duration leave = const Duration(seconds: 5),
    PageStore Function(Directory)? make,
    List<String> readOnly = const [],
  }) async {
    folder = binder ? bdir : dir;
    final first = launch();
    await first.load();
    final q = first.currentId!;
    final String id;
    if (binder) {
      final s = await first.addBinder(bdir.path);
      id = await first.createPage(binderPath: s.path);
    } else {
      id = q;
      await first.createPage();
    }
    await first.flush();
    final other = binder ? q : first.currentId!;
    final base = read('$id.canvas');
    final s = _S(
      first,
      id,
      other,
      base,
      box('only in the icloud copy', 100),
      box('only in the recovered copy', 300),
      box('only in the original', 200),
    );
    kill(first);
    await userDelete(File(pathOf('$id.canvas')));
    File(pathOf('$id-icloud-c0ffee01.canvas'))
        .writeAsStringSync(writePage(base.insertNode(s.inIcloud)));
    File(pathOf('$id-recovered-c0ffee02.canvas'))
        .writeAsStringSync(writePage(base.insertNode(s.inRecovered)));
    s.nb = launch(st: make?.call(dir), leave: leave, readOnly: readOnly);
    await s.nb.load();
    if (binder) await s.nb.addBinder(bdir.path);
    await s.nb.open(open ? id : other);
    await s.nb.flush();
    s.e = s.nb.pageFileForTest(id)!;
    s.c = s.e.contains('-icloud-')
        ? pathOf('$id-recovered-c0ffee02.canvas')
        : pathOf('$id-icloud-c0ffee01.canvas');
    return s;
  }

  String origPath(_S s) => pathOf('${s.id}.canvas');

  // The sync client brings the original back, edited elsewhere.
  void writeOriginal(_S s, {NotedPage Function(NotedPage)? change}) {
    var p = s.base.insertNode(s.inOrig);
    if (change != null) p = change(p);
    File(origPath(s)).writeAsStringSync(writePage(p));
  }

  Future<void> settle(_S s) async {
    await s.nb.checkFile(origPath(s));
    await s.nb.checkFolders();
    await s.nb.checkFolders();
    await s.nb.flush();
  }

  List<String> rows(Notebook nb) => [
    for (final u in [
      ...nb.unreadable,
      for (final b in nb.binders) ...b.unreadable,
    ])
      '${nameOf(u.path)}: ${u.reason}',
  ];

  Future<Set<String>> liveLabels(_S s) async {
    await s.nb.open(s.id);
    return s.labels(s.nb.current!.page);
  }

  // The page as a fresh notebook (a reload) shows it, and its header.
  Future<({Set<String> labels, String? title, AiAccess? access, String? file})> reloaded(_S s) async {
    final nb = launch(st: PageStore(folder == bdir ? dir : folder));
    await nb.load();
    if (folder == bdir) await nb.addBinder(bdir.path);
    final file = nb.pageFileForTest(s.id);
    final title = nb.pageTitleOf(s.id);
    final access = nb.ownAiAccess(s.id);
    await nb.open(s.id);
    final labels = s.labels(nb.current!.page);
    kill(nb);
    return (labels: labels, title: title, access: access, file: file);
  }

  Set<String> onDisk(_S s, String path) => s.labels(readAt(path));

  Future<int> kept(_S s) async =>
      (await s.nb.recoveryStoreForTest!.list()).entries.length;

  for (final open in [false, true]) {
    test('[seed 38 repro] the page is shown from a copy, then its original arrives: it is merged '
        '(${open ? 'the page is open' : 'the page is closed'})', () async {
      final s = await begin(open: open);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();

      expect(rows(s.nb).where((r) => r.contains('duplicate')), isEmpty);
      final live = await liveLabels(s);
      expect(live, all);
      expect(onDisk(s, origPath(s)), all);
      expect(File(s.e).existsSync(), isFalse);
      expect(File(s.c).existsSync(), isFalse);
      expect(await kept(s), 2, reason: 'each copy is kept in recovery');
      kill(s.nb);
      expect((await reloaded(s)).labels, live);
    });
  }

  test('Codex 1-7: the original is the page at once; checks, scans and opens agree; edits land in it', () async {
    final s = await begin();
    final inCopyOfO = <String>[];
    s.nb.syncHook = (point, path) async {
      if (point != 'copy-merged') return;
      inCopyOfO.add('${File(path).existsSync()} ${onDisk(s, origPath(s)).containsAll(onDisk(s, path).difference({'base'}))}');
    };
    writeOriginal(s);
    await s.nb.checkFile(origPath(s));
    expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
    expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)));
    // The copy's own check merges; the folder check settles the rest.
    await s.nb.checkFile(s.c);
    expect(onDisk(s, origPath(s)), containsAll({'orig', s.c.contains('-icloud-') ? 'icloud' : 'recovered'}));
    await s.nb.checkFolders();
    await s.nb.flush();
    expect(onDisk(s, origPath(s)), all);
    // A scan and an open agree with the registration.
    await s.nb.scanLocationForTest('');
    expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
    expect(await liveLabels(s), all);
    expect(inCopyOfO, everyElement('true true'), reason: 'the copy exists while the original holds its box');
    expect(inCopyOfO, isNotEmpty);
    // An edit after it lands in the original and survives a restart.
    s.nb.current!.insertBox(box('u', 400, id: 'u000000000000001'));
    await s.nb.flush();
    kill(s.nb);
    expect((await reloaded(s)).labels, {...all, 'u'});
    expect(onDisk(s, origPath(s)), {...all, 'u'});
  });

  group('3. a scan first', () {
    // O has another title and parent and a stricter AI access.
    NotedPage Function(NotedPage) change(_S s) => (p) => p.withMeta(
      p.meta.withTitle('Original title').withParent(s.other).withAiAccess(AiAccess.guarded),
    );

    Future<void> same3(_S s) async {
      final r = await reloaded(s);
      expect(s.nb.pageTitleOf(s.id), r.title);
      expect(s.nb.pageTitleOf(s.id), 'Original title');
      expect(s.nb.ownAiAccess(s.id), r.access);
      expect(s.nb.ownAiAccess(s.id), AiAccess.guarded);
      expect(s.nb.tree.descendantsOf(s.other), contains(s.id), reason: 'the parent is the reload\'s');
    }

    test('a scan before any check of O: the store keeps E until the scheduled check runs', () async {
      final s = await begin();
      writeOriginal(s, change: change(s));
      await s.nb.scanLocationForTest('');
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue, reason: 'the store stays on E');
      await s.nb.checkFolders(); // runs after the scheduled check of O
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      await settle(s);
      await same3(s);
      expect(await liveLabels(s), all);
    });

    test('C\'s event first', () async {
      final s = await begin();
      writeOriginal(s, change: change(s));
      await s.nb.checkFile(s.c);
      await settle(s);
      await same3(s);
    });

    test('the folder check reads the original only when the folder is free (0157)', () async {
      final s = await begin();
      writeOriginal(s);
      final log = IoLog();
      await countingIo(log, () async {
        final release = Completer<void>();
        final job = s.nb.folderLocks.run(dir, () => release.future);
        log.clear();
        final check = s.nb.checkFolders();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        log.ops.add(const IoOp('marker', 'released'));
        release.complete();
        await job;
        await check;
        final marker = log.ops.indexWhere((o) => o.kind == 'marker');
        final read = log.ops.indexWhere((o) => o.kind == 'read' && o.path.endsWith('${s.id}.canvas'));
        expect(read, isNonNegative, reason: 'O was read: ${log.ops}');
        expect(read, greaterThan(marker), reason: 'the read waited for the folder job: ${log.ops}');
      });
    });

    test('only the folder check', () async {
      final s = await begin();
      writeOriginal(s, change: change(s));
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      await same3(s);
    });
  });

  group('4. an ordinary same-id file A', () {
    for (final equal in [true, false]) {
      test('A ${equal ? 'equal to' : 'different from'} O: merges land in O, A is untouched and listed', () async {
        final s = await begin();
        final aPath = pathOf('dup${s.id}.canvas');
        // A, as the user's own file, comes first; O is made later (equal bytes
        // or a different page).
        final oText = writePage(s.base.insertNode(s.inOrig));
        File(aPath).writeAsStringSync(equal ? oText : writePage(s.base.insertNode(box('only in A', 50))));
        await s.nb.checkFile(aPath);
        expect(rows(s.nb), contains('dup${s.id}.canvas: duplicate page id ${s.id}'));
        File(origPath(s)).writeAsStringSync(oText);
        await settle(s);
        final aBytes = File(aPath).readAsStringSync();
        expect(aBytes, equal ? oText : isNot(oText));
        expect(onDisk(s, origPath(s)), all, reason: 'the merges land in O');
        expect(rows(s.nb), contains('dup${s.id}.canvas: duplicate page id ${s.id}'));
        expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
        expect(File(aPath).readAsStringSync(), aBytes);
        kill(s.nb);

        // A reload, with each listing order.
        final oFirst = nameOf(origPath(s)).compareTo(nameOf(aPath)) < 0 ? 'sort' : 'reverse';
        final aFirst = oFirst == 'sort' ? 'reverse' : 'sort';
        Future<({Notebook nb, Set<String> labels})> reloadWith(String order) async {
          listOrderForTest = order;
          try {
            return await IOOverrides.runWithIOOverrides(() async {
              final nb = launch(st: PageStore(Directory(dir.path)));
              await nb.load();
              await nb.open(s.id);
              return (nb: nb, labels: s.labels(nb.current!.page));
            }, TracingIoOverrides());
          } finally {
            listOrderForTest = null;
          }
        }

        // `<id>.canvas` is ranked first whatever the listing order (design-review-3
        // R-2), so O is the page after a reload with either order, A a duplicate.
        for (final order in [oFirst, aFirst]) {
          final r = await reloadWith(order);
          expect(same(r.nb.pageFileForTest(s.id), origPath(s)), isTrue, reason: 'O is the page ($order)');
          expect(r.labels, all);
          expect(rows(r.nb), contains('dup${s.id}.canvas: duplicate page id ${s.id}'));
          expect(onDisk(s, origPath(s)), all);
          expect(File(aPath).readAsStringSync(), aBytes);
          kill(r.nb);
        }
      });
    }
  });

  group('5. choices (0149 amended)', () {
    // The copy listed as a duplicate (O absent) is the one a user can choose.
    String dupOf(_S s) => s.c;

    test('(a) a user\'s choice keeps the page: O stays listed and nothing is written', () async {
      final s = await begin();
      await s.nb.adoptUnlistedPageFile(dupOf(s), s.id);
      expect(same(s.nb.pageFileForTest(s.id), dupOf(s)), isTrue);
      writeOriginal(s);
      final before = {for (final f in [s.e, s.c, origPath(s)]) f: File(f).readAsStringSync()};
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), dupOf(s)), isTrue);
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      for (final e in before.entries) {
        expect(File(e.key).readAsStringSync(), e.value, reason: nameOf(e.key));
      }
      expect(s.nb.chosenFileForTest(s.id).automatic, isFalse);
    });

    Future<_S> promoted({bool open = false}) async {
      final s = await begin();
      await s.nb.adoptUnlistedPageFile(dupOf(s), s.id);
      await userDelete(File(dupOf(s)));
      await s.nb.filesChanged([dupOf(s)]);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      final chosen = s.nb.chosenFileForTest(s.id);
      expect(chosen.automatic, isTrue, reason: 'an automatic promotion');
      expect(same(chosen.path, s.e), isTrue);
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue);
      if (open) await s.nb.open(s.id);
      return s;
    }

    for (final open in [false, true]) {
      test('(b) an automatically promoted copy yields to its original (${open ? 'open' : 'closed'}); no choice remains', () async {
        final s = await promoted(open: open);
        // C was deleted from outside: put it back as a copy of the original,
        // as a sync client would, so that there is something to merge.
        File(s.c).writeAsStringSync(writePage(s.base.insertNode(s.c.contains('-icloud-') ? s.inIcloud : s.inRecovered)));
        await s.nb.checkFile(s.c); // a copy that arrived: its event
        writeOriginal(s);
        await settle(s);
        expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
        expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)));
        expect(s.nb.chosenFileForTest(s.id).path, isNull);
        expect(File(s.e).existsSync(), isFalse);
        expect(File(s.c).existsSync(), isFalse);
        expect(onDisk(s, origPath(s)), all);
      });
    }

    test('(c) a user\'s choice after a promotion clears it: O is listed and D keeps the page', () async {
      final s = await promoted();
      final d = pathOf('${s.id}-icloud-c0ffee03.canvas');
      File(d).writeAsStringSync(writePage(s.base.insertNode(box('only in D', 60))));
      await s.nb.checkFile(d);
      expect(rows(s.nb), contains('${nameOf(d)}: duplicate page id ${s.id}'));
      await s.nb.adoptUnlistedPageFile(d, s.id);
      expect(s.nb.chosenFileForTest(s.id).automatic, isFalse);
      writeOriginal(s);
      final before = File(origPath(s)).readAsStringSync();
      await settle(s);
      expect(same(s.nb.pageFileForTest(s.id), d), isTrue);
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      expect(File(origPath(s)).readAsStringSync(), before);
    });
  });

  group('6. the open page', () {
    test('the 0200 merge runs, and C merges within the same folder check', () async {
      final s = await begin(open: true);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      await s.nb.flush();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(File(s.e).existsSync(), isFalse);
      expect(File(s.c).existsSync(), isFalse, reason: 'merged by the same check, with no event for C');
      expect(onDisk(s, origPath(s)), all);
      expect(s.labels(s.nb.current!.page), all);
    });

    test('a scan while open, before O\'s check: the own-copy merge still runs, and later saves land in O', () async {
      final s = await begin(open: true);
      writeOriginal(s);
      await s.nb.scanLocationForTest('');
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      s.nb.current!.insertBox(box('u', 400, id: 'u000000000000002'));
      await s.nb.flush();
      expect(onDisk(s, origPath(s)), {...all, 'u'});
    });

    test('the binder goes away and comes back while P is open: everything is merged', () async {
      final s = await begin(open: true, binder: true);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      // Step 8 ran: C is typed with the page's id.
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(
        s.nb.pendingReconcileForTest.where((p) => p.ownedCopy == s.c && p.pageId == s.id),
        isNotEmpty,
        reason: 'C is typed with the page id',
      );
      final gone = Directory('${root.path}${sep}gone');
      await userMove(bdir, gone.path);
      await s.nb.checkFolders();
      await userMove(gone, bdir.path);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();
      expect(onDisk(s, origPath(s)), all);
      expect(File(s.c).existsSync(), isFalse);
    });
  });

  group('7. a busy page', () {
    test('O arrives while a timed-out leave-save keeps P busy: O stays listed; the next folder check reclaims it', () async {
      late _StallStore store;
      final s = await begin(open: true, leave: const Duration(milliseconds: 300), make: (d) => store = _StallStore(d));
      s.nb.current!.insertBox(box('typed', 500, id: 'u000000000000003'));
      store.stall = Completer<void>();
      unawaited(s.nb.flush());
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await s.nb.open(s.other); // leaving cuts the hung save
      expect(s.nb.isBusy(s.id), isTrue);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue, reason: 'busy: not given back');
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      // E changes and is checked before the next folder check: P stays at E.
      final eText = File(s.e).readAsStringSync();
      final oText = File(origPath(s)).readAsStringSync();
      File(s.e).writeAsStringSync(writePage(readAt(s.e).insertNode(box('E changed', 600, id: 'e000000000000004'))));
      final changed = File(s.e).readAsStringSync();
      await s.nb.checkFile(s.e);
      expect(eText, isNot(changed));
      expect(rows(s.nb).where((r) => r.startsWith(nameOf(s.e))), isEmpty, reason: 'E is not listed');
      expect(s.nb.registeredPathForTest(s.id), norm(s.e));
      expect(File(origPath(s)).readAsStringSync(), oText, reason: 'nothing is written');
      store.stall!.complete();
      for (var i = 0; i < 100 && s.nb.isBusy(s.id); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(s.nb.isBusy(s.id), isFalse);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
    });

    test('a leave-save queued and hung, not timed out: O stays listed until it ends (the detached-save guard, held by _owned; _declaresPage is the next test)', () async {
      late _StallStore store;
      final s = await begin(open: true, make: (d) => store = _StallStore(d));
      s.nb.current!.insertBox(box('typed', 500, id: 'u000000000000003'));
      store.stall = Completer<void>();
      final leaving = s.nb.open(s.other); // the leave-save is queued and hangs
      await Future<void>.delayed(const Duration(milliseconds: 150));
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue, reason: 'a queued save declares P: not given back');
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      store.stall!.complete();
      await leaving;
      for (var i = 0; i < 100 && s.nb.isBusy(s.id); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await s.nb.flush();
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
    });

    test('a closed remote merge declaring P (queued and hung, P not busy): O stays listed until it ends (guard of _declaresPage)', () async {
      late _StallStore store;
      final s = await begin(make: (d) => store = _StallStore(d));
      final e = readAt(s.e);
      final remote = e.insertNode(box('remote', 650, id: 'r000000000000007'));
      store.stall = Completer<void>();
      addTearDown(() {
        if (!(store.stall?.isCompleted ?? true)) store.stall!.complete();
      });
      writeOriginal(s);
      // O's check is between its read and its decision when the job is queued.
      final atRead = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      s.nb.syncHook = (point, path) async {
        if (point == 'check-read' && same(path, origPath(s)) && !atRead.isCompleted) {
          atRead.complete();
          await release.future;
        }
      };
      final checking = s.nb.checkFile(origPath(s));
      await atRead.future.timeout(const Duration(seconds: 20));
      final merging = s.nb.mergeRemote(s.e, utf8.encode(writePage(e)), utf8.encode(writePage(remote)));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.nb.isBusy(s.id), isFalse, reason: 'P is closed and not busy: only the job declares it');
      s.nb.syncHook = null;
      release.complete();
      await checking;
      expect(same(s.nb.pageFileForTest(s.id), s.e), isTrue, reason: 'a job declares P: not given back');
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      store.stall!.complete();
      await merging;
      await s.nb.flush();
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(onDisk(s, origPath(s)), containsAll(all));
    });
  });

  group('8. a delete hold', () {
    test('(a) R has run, a hold stops the retries; undo brings the page back at O and the copies merge', () async {
      final s = await begin();
      writeOriginal(s);
      final hold = Completer<void>();
      var held = 0;
      s.nb.syncHook = (point, path) async {
        if (point == 'conflict-copy-closed') {
          held++;
          await hold.future;
        }
      };
      unawaited(s.nb.checkFile(origPath(s)));
      for (var i = 0; i < 100 && held == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(held, greaterThan(0), reason: 'the first retry is held');
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue, reason: 'R only: the page is at O');
      final d = await s.nb.delete(s.id); // while the retries are held
      expect(d.pages, hasLength(1), reason: 'deleted: ${d.keptNote}');
      hold.complete();
      s.nb.syncHook = null;
      final cBefore = File(s.c).existsSync();
      await s.nb.checkFolders();
      await s.nb.watcherLookForTest(origPath(s));
      await s.nb.checkFile(s.c);
      expect(s.nb.deleteHoldsForTest(s.id), isTrue);
      if (cBefore) expect(File(s.c).existsSync(), isTrue, reason: 'not merged during the hold');
      expect(s.nb.registeredPathForTest(s.id), isNull, reason: 'not registered during the hold');
      await s.nb.undoDelete(d);
      await settle(s);
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(await liveLabels(s), all);
      kill(s.nb);
      expect((await reloaded(s)).labels, all);
    });

    test('(b) guard: O arrives during a hold: R does not run (E is not listed and nothing is pinned)', () async {
      final s = await begin();
      final d = await s.nb.delete(s.id);
      expect(d.pages, hasLength(1), reason: 'deleted: ${d.keptNote}');
      expect(s.nb.deleteHoldsForTest(s.id), isTrue);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      expect(rows(s.nb).where((r) => r.startsWith(nameOf(s.e))), isEmpty, reason: 'R would list E as a duplicate');
      expect(s.nb.chosenFileForTest(s.id).path, isNull);
      s.nb.discardDeleted(d);
    });

    test('(b) rollback: O arrives during a hold, then Undo: R does not run; registration, rows and content equal a reload', () async {
      final s = await begin();
      final d = await s.nb.delete(s.id);
      expect(d.pages, hasLength(1), reason: 'deleted: ${d.keptNote}');
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      try {
        await s.nb.undoDelete(d);
      } on NotebookException catch (e) {
        // A newer file (O) was in the place: the version is merged into it.
        expect(e.message, contains('merged'));
      }
      expect(rows(s.nb).where((r) => r.startsWith(nameOf(s.e)) && r.contains('duplicate')), isEmpty, reason: 'R did not list E');
      await settle(s);
      final live = await liveLabels(s);
      final liveFile = s.nb.pageFileForTest(s.id);
      final liveRows = rows(s.nb);
      kill(s.nb);
      final r = await reloaded(s);
      expect(r.labels, live);
      expect(same(r.file, liveFile ?? ''), isTrue, reason: 'the registration equals a reload');
      expect(liveRows.where((x) => x.contains('duplicate')), isEmpty, reason: 'rows: $liveRows');
    });

    test('(c) P is deleted from E; O arrives during the hold and is registered (pre-existing); C is typed, not retried; after the hold the next folder check merges it', () async {
      final s = await begin();
      final d = await s.nb.delete(s.id);
      expect(d.pages, hasLength(1), reason: 'deleted: ${d.keptNote}');
      expect(s.nb.deleteHoldsForTest(s.id), isTrue);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      expect(s.nb.chosenFileForTest(s.id).path, isNull);
      await s.nb.checkFolders();
      expect(File(s.c).existsSync(), isTrue, reason: 'not merged during the hold');
      s.nb.discardDeleted(d); // let go
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();
      // E went with the delete; C is merged into O, as a reload does.
      expect(File(s.c).existsSync(), isFalse);
      final cLabel = s.c.contains('-icloud-') ? 'icloud' : 'recovered';
      expect(onDisk(s, origPath(s)), {'orig', cLabel});
      kill(s.nb);
      expect((await reloaded(s)).labels, {'orig', cLabel});
    });

    test('(d) E vanishes while O is listed (the guard failed): the original is registered by the changed event, and C is merged', () async {
      late _StallStore store;
      final s = await begin(open: true, leave: const Duration(milliseconds: 300), make: (d) => store = _StallStore(d));
      s.nb.current!.insertBox(box('typed', 500, id: 'u000000000000003'));
      store.stall = Completer<void>();
      unawaited(s.nb.flush());
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await s.nb.open(s.other);
      expect(s.nb.isBusy(s.id), isTrue);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      expect(rows(s.nb), contains('${nameOf(origPath(s))}: duplicate page id ${s.id}'));
      // E (the page's file) vanishes: its duplicates are looked at again.
      File(s.e).deleteSync();
      final told = s.nb.filesChanged([s.e]); // takes the page's id at once
      store.stall!.complete(); // the hung save ends, and the scans it held up run
      await told;
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)));
      expect(File(s.c).existsSync(), isFalse, reason: 'C is merged');
      final cLabel = s.c.contains('-icloud-') ? 'icloud' : 'recovered';
      expect(onDisk(s, origPath(s)), containsAll({'orig', cLabel}));
    });
  });

  group('9. a pull-only place', () {
    test('R re-points; E and C are plain duplicates with no typed entry and no retry', () async {
      final s = await begin(binder: true, readOnly: [bdir.path]);
      writeOriginal(s);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      expect(s.nb.pendingReconcileForTest.where((p) => p.pageId != null), isEmpty);
      expect(rows(s.nb), containsAll([
        '${nameOf(s.e)}: duplicate page id ${s.id}',
        '${nameOf(s.c)}: duplicate page id ${s.id}',
      ]));
      expect(File(s.e).existsSync(), isTrue, reason: 'nothing is merged or deleted here');
      expect(File(s.c).existsSync(), isTrue);
      kill(s.nb);
      final r = await reloaded(s);
      expect(same(r.file, origPath(s)), isTrue);
    });
  });

  group('10. a held binder (0184)', () {
    test('R\'s rows are checked during the hold and stay typed with the page\'s id; after it they merge', () async {
      final s = await begin(binder: true);
      writeOriginal(s);
      // The first retries fail, so the rows stay typed and unmerged.
      Notebook.failEveryRetryForTest = true;
      addTearDown(() => Notebook.failEveryRetryForTest = false);
      await s.nb.checkFile(origPath(s));
      await s.nb.checkFolders();
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
      bool typed(String c) => s.nb.pendingReconcileForTest.any((p) => p.ownedCopy == c && p.pageId == s.id);
      expect(typed(s.e) && typed(s.c), isTrue, reason: 'R only: both typed with the page\'s id');
      Notebook.failEveryRetryForTest = false;
      // Another binder's file takes the folder: held.
      final binderFile = File('${bdir.path}$sep$binderFileName');
      final own = binderFile.readAsStringSync();
      binderFile.writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[2]).write());
      await s.nb.checkBinderFile(binderFile.path);
      expect(s.nb.binders.single.hold, BinderHold.otherBinder);
      await s.nb.checkFolders();
      for (final c in [s.e, s.c]) {
        await s.nb.checkFile(c);
        expect(typed(c), isTrue, reason: '${nameOf(c)} stays typed during the hold');
        expect(File(c).existsSync(), isTrue);
      }
      binderFile.writeAsStringSync(own);
      await s.nb.checkBinderFile(binderFile.path);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();
      expect(onDisk(s, origPath(s)), all);
      expect(File(s.e).existsSync(), isFalse);
      expect(File(s.c).existsSync(), isFalse);
    });
  });

  group('11. a crash or a lost folder', () {
    for (final point in ['original-read', 'copy-merged', 'copy-deleted']) {
      test('dispose at $point, then relaunch: every marker is present and live equals a reload', () async {
        final s = await begin();
        writeOriginal(s);
        final reached = Completer<void>();
        final dead = Completer<void>();
        // Released only when the test ends: a dead process does not go on writing.
        addTearDown(() {
          if (!dead.isCompleted) dead.complete();
        });
        s.nb.syncHook = (p, path) async {
          if (p == point && !reached.isCompleted) {
            reached.complete();
            await dead.future; // the process dies here
          }
        };
        unawaited(s.nb.checkFile(origPath(s)));
        unawaited(s.nb.checkFolders());
        await reached.future.timeout(const Duration(seconds: 20));
        kill(s.nb);
        final r = await reloaded(s);
        expect(r.labels, all);
        expect(onDisk(s, origPath(s)), all);
      });
    }

    test('the folder is lost after R and comes back: the stale pin is dropped and everything is merged', () async {
      final s = await begin(binder: true);
      writeOriginal(s);
      final hold = Completer<void>();
      var held = 0;
      s.nb.syncHook = (point, path) async {
        if (point == 'conflict-copy-closed') {
          held++;
          await hold.future;
        }
      };
      unawaited(s.nb.checkFile(origPath(s)));
      for (var i = 0; i < 100 && held == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)), reason: 'R only');
      expect(s.nb.pendingReconcileForTest.where((p) => p.pageId == s.id), isNotEmpty);
      s.nb.syncHook = null;
      hold.complete();
      await s.nb.flush();
      final gone = Directory('${root.path}${sep}gone');
      await userMove(bdir, gone.path);
      await s.nb.checkFolders();
      await userMove(gone, bdir.path);
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.checkFolders();
      await s.nb.flush();
      expect(onDisk(s, origPath(s)), all);
      expect(same(s.nb.pageFileForTest(s.id), origPath(s)), isTrue);
    });
  });

  group('12. a closed content-only merge', () {
    // P is closed and registered at <id>.canvas (search is on), and a copy of it
    // changes only a box: the side state is what a save at O would have set.
    BoxCodec<Object?> codec() => modules.codecs.codecFor('noted.note')!;
    BoxRecord withText(BoxRecord b, String text) => commitBox(b, codec(), codec().decode(_doc(text), 1));

    // O holds a shared box; P is registered at O and closed.
    Future<(_S, BoxRecord, NotedPage)> closedAtOriginal() async {
      final s = await begin();
      final shared = box('shared', 100, id: 'a000000000000001');
      final o0 = s.base.insertNode(shared);
      File(origPath(s)).writeAsStringSync(writePage(o0));
      await settle(s);
      await s.nb.open(s.other);
      expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)));
      return (s, shared, o0);
    }

    List<NotedPage> track(Notebook nb) {
      final seen = <NotedPage>[];
      nb.onPageContent = (loc, page) => seen.add(page);
      return seen;
    }

    String copyAt(_S s) => pathOf('${s.id}-icloud-c0ffee09.canvas');

    test('a copy that adds a box: the search sees it, the tree is not rebuilt for an unchanged header (guard of M)', () async {
      final (s, _, o0) = await closedAtOriginal();
      final seen = track(s.nb);
      final tree = s.nb.tree;
      File(copyAt(s)).writeAsStringSync(writePage(o0.insertNode(box('only in the copy', 700, id: 'c000000000000005'))));
      await s.nb.checkFile(copyAt(s));
      expect(File(copyAt(s)).existsSync(), isFalse);
      expect(seen.any((p) => p.nodes.any((n) => n.id == 'c000000000000005')), isTrue, reason: 'search is told the merged page');
      expect(identical(s.nb.tree, tree), isTrue, reason: 'unchanged header: no rebuild');
      expect(s.nb.registeredPathForTest(s.id), norm(origPath(s)));
    });

    test('the same box edited on both sides: the conflict flag is set before P opens (guard of M)', () async {
      final (s, shared, o0) = await closedAtOriginal();
      File(origPath(s)).writeAsStringSync(writePage(o0.replaceNode(withText(shared, 'original side'))));
      File(copyAt(s)).writeAsStringSync(writePage(o0.replaceNode(withText(shared, 'copy side'))));
      await s.nb.checkFile(copyAt(s));
      expect(File(copyAt(s)).existsSync(), isFalse);
      expect(s.nb.hasConflict(s.id), isTrue);
    });

    test('O changed on disk (a new title) with its known text stale, and a copy adds a box: the title is updated', () async {
      final (s, _, o0) = await closedAtOriginal();
      File(origPath(s)).writeAsStringSync(writePage(o0.withMeta(o0.meta.withTitle('Changed elsewhere'))));
      File(copyAt(s)).writeAsStringSync(writePage(o0.insertNode(box('x', 700, id: 'c000000000000006'))));
      final tree = s.nb.tree;
      await s.nb.checkFile(copyAt(s));
      expect(s.nb.pageTitleOf(s.id), 'Changed elsewhere');
      expect(identical(s.nb.tree, tree), isFalse, reason: 'the header changed: the tree is rebuilt');
    });
  });
}
