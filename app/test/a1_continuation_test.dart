// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A1 (run 2026-12-01-02, task 3 phase 1): a save of a page that has closed is
// refused because its file moved on (0207), and the accepted content is kept
// only in a recovery entry (or a copy) while the page's file, and so the live
// notebook, lacks it. These tests force that state without sleeps and then
// make a new edit BEFORE anything reconciles, save, kill and restart: nothing
// accepted, and nothing newly typed, may be lost, and a deleted box stays
// deleted. They also record the schedule (the saves' queueing, the sync
// hook's points, the entry's base).

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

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

// A store whose next compare-and-swap replace first runs [beforeReplaceOnce].
class GateStore extends PageStore {
  GateStore(super.directory);

  Future<void> Function()? beforeReplaceOnce;
  int replaces = 0;

  // Runs once, first in the next read of a page's text (another writer landing).
  Future<void> Function()? beforeReadOnce;

  // Thrown by every replace while set (a passing failure that persists).
  Object? failReplace;

  @override
  Future<String> readText(String pageId) async {
    final hook = beforeReadOnce;
    beforeReadOnce = null;
    await hook?.call();
    return super.readText(pageId);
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
  }) async {
    replaces++;
    final fail = failReplace;
    if (fail != null) throw fail;
    final gate = beforeReplaceOnce;
    beforeReplaceOnce = null;
    await gate?.call();
    return super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      onPublishStamp: onPublishStamp,
    );
  }
}

void main() {
  late GateStore gate;
  late Directory root;
  late Directory dir;
  late Directory rec;
  late Notebook nb;
  late ModuleRegistry modules;
  final sep = Platform.pathSeparator;
  final schedule = <String>[];

  Notebook makeNotebook() => Notebook(
    gate,
    modules,
    saveDelay: const Duration(hours: 1),
    recoveryDirectory: rec,
    backoffFirst: const Duration(
      hours: 1,
    ), // the retry does not fire inside a test
    folderCheckInterval: Duration.zero,
    copyRetireAfter: const Duration(hours: 1),
    leaveSaveLimit: const Duration(milliseconds: 200),
  );

  setUp(() async {
    schedule.clear();
    root = await Directory.systemTemp.createTemp('noted_a1');
    dir = await Directory('${root.path}${sep}pages').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
    gate = GateStore(dir);
    nb = makeNotebook();
    Notebook.saveTraceForTest = (s) => schedule.add('trace: $s');
    await nb.load();
    await nb.flush();
  });

  tearDown(() async {
    Notebook.saveTraceForTest = null;
    nb.dispose();
    await deleteTestFolder(root);
  });

  BoxRecord noteBox(String text, {Bounds at = const Bounds(10, 10, 200, 40)}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(createBox(codec, at), codec, codec.decode(doc(text), 1));
  }

  String pathOf(String id) => '${dir.path}$sep$id.canvas';
  NotedPage onDisk(String id) => readPage(File(pathOf(id)).readAsStringSync());
  String short(String? text) =>
      text == null ? 'null' : contentHash(text.codeUnits).substring(0, 8);
  Set<String> boxIds(NotedPage p) => {
    for (final n in p.nodes)
      if (n is BoxRecord) n.id,
  };

  // A kill: the notebook is dropped with whatever it had not written, and a new
  // one starts over the same folders.
  Future<void> killAndRestart() async {
    nb.dispose();
    nb = makeNotebook();
    await nb.load();
    await nb.recoverNowForTest();
    await nb.flush();
  }

  // The forced A1 state: page [id] (holding [kept], which the user then deletes)
  // has a save held in its replace; the user adds [last], the page closes (the
  // leave times out), another writer's file with [theirs] lands, and the held
  // save and the queued leave save are refused. The page's file lacks [mine]
  // and [last]; a recovery entry holds them.
  Future<
    ({
      String id,
      String second,
      BoxRecord kept,
      BoxRecord mine,
      BoxRecord last,
      BoxRecord theirs,
      String atSnapshot,
      String newer,
    })
  >
  forceA1() async {
    final id = nb.currentId!;
    final second = await nb.createPage();
    await nb.open(id);
    final kept = nb.current!.createBoxAt(const Bounds(5, 5, 0, 0));
    await nb.flush(); // the file holds `kept`
    final path = pathOf(id);
    final atSnapshot = File(path).readAsStringSync();
    schedule.add(
      'page open, file ${short(atSnapshot)}, boxes ${boxIds(onDisk(id)).length}',
    );
    nb.syncHook = (point, p) async {
      schedule.add('hook: $point ${p.split(sep).last}');
    };
    final mine = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0));
    nb.current!.delete(
      kept.id,
    ); // an intentional deletion, in the same snapshots
    final held = Completer<void>();
    final reached = Completer<void>();
    gate.beforeReplaceOnce = () async {
      schedule.add(
        'replace of the first save reached, file ${short(File(path).readAsStringSync())}',
      );
      reached.complete();
      await held.future;
    };
    unawaited(nb.flush());
    await reached.future.timeout(const Duration(seconds: 5));
    final last = nb.current!.createBoxAt(const Bounds(30, 30, 0, 0));
    await nb.open(second).timeout(const Duration(seconds: 5));
    expect(
      nb.currentId,
      second,
      reason: 'the leave timed out and the page closed while the save is held',
    );
    schedule.add('page closed');
    final theirs = noteBox('theirs', at: const Bounds(400, 10, 200, 40));
    final newer = writePage(onDisk(id).insertNode(theirs));
    File(path).writeAsStringSync(newer);
    nb.setKnownTextForTest(path, newer);
    schedule.add('another writer: file ${short(newer)}, known text set');
    held.complete();
    await nb.flush();
    schedule.add('after flush: file ${short(File(path).readAsStringSync())}');
    schedule.add('stuck: ${nb.stuckStateForTest(id)}');
    return (
      id: id,
      second: second,
      kept: kept,
      mine: mine,
      last: last,
      theirs: theirs,
      atSnapshot: atSnapshot,
      newer: newer,
    );
  }

  void dumpSchedule(String title) {
    debugPrint('--- schedule: $title\n${schedule.join('\n')}');
  }

  group('the refused closed save: state and continuation', () {
    test('the state: the file lacks the accepted boxes, the entry holds them with the snapshot as its base', () async {
      final s = await forceA1();
      final onDiskNow = onDisk(s.id);
      expect(onDiskNow.node(s.theirs.id), isNotNull);
      expect(
        onDiskNow.node(s.mine.id),
        isNull,
        reason: 'the live page lacks it: A1',
      );
      expect(onDiskNow.node(s.last.id), isNull);
      expect(
        onDiskNow.node(s.kept.id),
        isNotNull,
        reason: 'the deletion is not in the file yet',
      );
      final entry = (await nb.pendingRecovery()).entries
          .where((e) => e.pageId == s.id)
          .single;
      expect(entry.page.node(s.mine.id), isNotNull);
      expect(entry.page.node(s.last.id), isNotNull);
      expect(
        entry.page.node(s.kept.id),
        isNull,
        reason: 'the entry carries the deletion',
      );
      expect(
        entry.baseText,
        s.atSnapshot,
        reason: 'the base is the file text queued against, not the newer file',
      );
      schedule.add(
        'entry base ${short(entry.baseText)} (snapshot ${short(s.atSnapshot)}, newer ${short(s.newer)})',
      );
      dumpSchedule('the state');
    });

    // Waits until the saves the leave left behind have ended (the page is no
    // longer busy), bounded; no fixed sleep.
    Future<void> untilFree(String id) async {
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (!nb.stuckStateForTest(id).startsWith('busy=null') &&
          DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      schedule.add('free: ${nb.stuckStateForTest(id)}');
    }

    // The page is opened at once, while the saves the leave left behind still
    // run: it shows the kept changes read-only, so nothing can be typed over a
    // file that lacks them. The kill finds everything.
    test('reopened while the old saves run: a read-only preview of the kept changes; kill, restart: nothing lost', () async {
      final s = await forceA1();
      await nb.open(s.id);
      schedule.add(
        'reopened: readOnly=${nb.current!.readOnly} reason=${nb.readOnlyReason} trouble=${nb.trouble.kind} ${nb.trouble.reason}',
      );
      expect(nb.current!.readOnly, isTrue);
      expect(nb.trouble.kind, TroubleKind.preview);
      final shown = nb.current!.page;
      expect(
        shown.node(s.mine.id),
        isNotNull,
        reason: 'the preview holds the kept boxes',
      );
      expect(shown.node(s.last.id), isNotNull);
      expect(shown.node(s.theirs.id), isNotNull);
      expect(shown.node(s.kept.id), isNull, reason: 'and the deletion');
      expect(
        () => nb.current!.createBoxAt(const Bounds(60, 60, 0, 0)),
        throwsStateError,
      );
      await killAndRestart();
      final after = onDisk(s.id);
      expect(after.node(s.mine.id), isNotNull);
      expect(after.node(s.last.id), isNotNull);
      expect(after.node(s.theirs.id), isNotNull);
      expect(after.node(s.kept.id), isNull);
      dumpSchedule('preview while busy');
    });

    // The decisive continuation: the saves left behind have ended and the entry
    // is not yet replayed; the page is opened, edited, saved, and the app is
    // killed before anything else reconciles.
    for (final deleteTheirs in [false, true]) {
      test(
        'a new edit before reconciliation, saved, kill, restart: nothing lost${deleteTheirs ? ', a box deleted after stays deleted' : ''}',
        () async {
          final s = await forceA1();
          await untilFree(s.id);
          schedule.add(
            'entry pending before reopen: ${(await nb.pendingRecovery()).entries.length}, file lacks mine: ${onDisk(s.id).node(s.mine.id) == null}',
          );
          await nb.open(s.id);
          schedule.add(
            'reopened: readOnly=${nb.current!.readOnly} reason=${nb.readOnlyReason} trouble=${nb.trouble.kind} ${nb.trouble.reason}',
          );
          schedule.add(
            'reopened: screen holds ${boxIds(nb.current!.page).length} boxes, mine=${nb.current!.page.node(s.mine.id) != null}, '
            'entry pending ${(await nb.pendingRecovery()).entries.length}, file lacks mine: ${onDisk(s.id).node(s.mine.id) == null}',
          );
          final typed = nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
          if (deleteTheirs) nb.current!.delete(s.theirs.id);
          await nb.flush();
          schedule.add(
            'typed ${typed.id} saved: file ${short(File(pathOf(s.id)).readAsStringSync())}, '
            'entry pending ${(await nb.pendingRecovery()).entries.length}',
          );
          expect(
            onDisk(s.id).node(typed.id),
            isNotNull,
            reason: 'the new edit is saved',
          );
          await killAndRestart();
          final after = onDisk(s.id);
          schedule.add(
            'after restart: ${boxIds(after).length} boxes, entry pending ${(await nb.pendingRecovery()).entries.length}',
          );
          dumpSchedule('continuation, deleteTheirs=$deleteTheirs');
          expect(
            after.node(s.mine.id),
            isNotNull,
            reason: 'the accepted box survives',
          );
          expect(
            after.node(s.last.id),
            isNotNull,
            reason: 'the accepted box survives',
          );
          expect(
            after.node(typed.id),
            isNotNull,
            reason: 'the new edit survives',
          );
          expect(
            after.node(s.kept.id),
            isNull,
            reason: 'the deletion made before stays deleted',
          );
          if (deleteTheirs) {
            expect(
              after.node(s.theirs.id),
              isNull,
              reason: 'the deletion made after stays deleted',
            );
          } else {
            expect(after.node(s.theirs.id), isNotNull);
          }
          await nb.open(s.id);
          expect(
            boxIds(nb.current!.page),
            boxIds(after),
            reason: 'the same page after the restart',
          );
        },
      );
    }

    // A closed page is changed before the entry replays (renamed in the tree),
    // then killed: the title and the kept boxes both survive.
    test('the page renamed before reconciliation, kill, restart: the title and the kept boxes survive', () async {
      final s = await forceA1();
      await untilFree(s.id);
      await nb.rename(s.id, 'Renamed');
      await nb.flush();
      schedule.add(
        'renamed: file ${short(File(pathOf(s.id)).readAsStringSync())}, entry pending ${(await nb.pendingRecovery()).entries.length}',
      );
      await killAndRestart();
      final after = onDisk(s.id);
      dumpSchedule('rename');
      expect(after.meta.title, 'Renamed');
      expect(after.node(s.mine.id), isNotNull);
      expect(after.node(s.last.id), isNotNull);
      expect(after.node(s.theirs.id), isNotNull);
      expect(after.node(s.kept.id), isNull);
    });
  });

  group('a copy not yet merged', () {
    // The accepted content is only in a conflict copy of the page's file (a
    // version the notebook has not looked at): a new edit, a save, a kill, and a
    // restart that finds the copy.
    for (final deleteKept in [false, true]) {
      test(
        'a new edit saved before the copy is looked at, kill, restart: both survive${deleteKept ? '; a box deleted meanwhile comes back (the copy merge deletes nothing)' : ''}',
        () async {
          final id = nb.currentId!;
          final kept = nb.current!.createBoxAt(const Bounds(5, 5, 0, 0));
          await nb.flush();
          final base = onDisk(id);
          final theirs = noteBox('theirs', at: const Bounds(400, 10, 200, 40));
          final copy = File(
            '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas',
          );
          copy.writeAsStringSync(writePage(base.insertNode(theirs)));
          final typed = nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
          if (deleteKept) {
            nb.current!.delete(kept.id); // the copy still has the box
          }
          await nb.flush();
          expect(
            onDisk(id).node(theirs.id),
            isNull,
            reason: 'the live page lacks the copy\'s box',
          );
          await killAndRestart();
          final after = onDisk(id);
          expect(
            after.node(theirs.id),
            isNotNull,
            reason: 'the copy\'s box survives',
          );
          expect(
            after.node(typed.id),
            isNotNull,
            reason: 'the new edit survives',
          );
          // A copy is merged as a union (0053): the other side's older copy still
          // holds the deleted box. Documented here, not a loss of accepted content.
          expect(after.node(kept.id), isNotNull);
        },
      );
    }
  });

  // The reload equivalence harness's reading of a row (icloud_reload_equivalence_test.dart,
  // the "lagging" rule): a reload may hold more than the live page only for a copy listed
  // `Could not be merged ... versionsPending`.
  bool harnessExcuses(String id) => nb.unreadable.any(
    (u) =>
        (u.path.contains('$id-') || u.path.contains('$id.')) &&
        u.reason.contains('Could not be merged') &&
        u.reason.contains('versionsPending'),
  );

  List<String> rowsOf(String id) => [
    for (final u in nb.unreadable)
      if (u.path.contains(id)) '${u.path.split(sep).last}: ${u.reason}',
  ];

  // The live notebook's own settle: ticks, folder checks, scans, checks of the
  // files, a flush (as the harness's settle does, without its clock).
  Future<void> liveSettle(String id) async {
    for (var round = 0; round < 3; round++) {
      await nb.folderTickForTest();
      await nb.checkFolders();
      await nb.scanLocationForTest('');
      await nb.discoveryIdle;
      await nb.checkFile(pathOf(id));
      await nb.flush();
    }
  }

  // A closed page [id] whose conflict copy holds box X, which the page lacks.
  Future<({String id, BoxRecord x, String copy, NotedPage base})>
  closedWithCopy() async {
    final id = nb.currentId!;
    await nb.createPage(); // the page closes
    await nb.flush();
    final base = onDisk(id);
    final x = noteBox('only in the copy', at: const Bounds(300, 300, 200, 40));
    final copy = '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas';
    File(copy).writeAsStringSync(writePage(base.insertNode(x)));
    return (id: id, x: x, copy: copy, base: base);
  }

  group('GPT lead (b): the closed branch reports a changed read-back as a plain FormatException', () {
    // Another writer's valid file lands between the merge's publish and its
    // read-back. The open branch calls that a passing failure (the copy is tried
    // again); the closed branch throws a FormatException, so the copy stays listed
    // for good and nothing tries it again until the next start.
    test('live lacks the copy\'s box for good, a reload has it; the harness would not excuse it', () async {
      final s = await closedWithCopy();
      final w = noteBox(
        'written by the other writer',
        at: const Bounds(100, 100, 200, 40),
      );
      nb.syncHook = (point, p) async {
        schedule.add('hook: $point ${p.split(sep).last}');
        if (point == 'original-read') {
          gate.beforeReadOnce = () async {
            // The read-back is the next read of the page's text.
            File(pathOf(s.id))
                .writeAsStringSync(writePage(s.base.insertNode(w)));
            schedule.add('another writer lands before the read-back');
          };
        }
      };
      await nb.checkFile(s.copy);
      schedule.add('rows after the merge: ${rowsOf(s.id)}');
      expect(rowsOf(s.id).single, contains('Could not be merged'));
      expect(
        rowsOf(s.id).single,
        contains('the saved page differs from what was written'),
      );
      await liveSettle(s.id);
      schedule.add('rows after the live settle: ${rowsOf(s.id)}');
      expect(
        rowsOf(s.id),
        hasLength(1),
        reason: 'still listed after every tick and scan: not retried',
      );
      expect(
        File(s.copy).existsSync(),
        isTrue,
        reason: 'the copy is kept: nothing is lost',
      );
      await nb.open(s.id);
      final live = boxIds(nb.current!.page);
      expect(live, contains(w.id));
      expect(
        live,
        isNot(contains(s.x.id)),
        reason: 'live lacks the box the copy holds',
      );
      expect(
        harnessExcuses(s.id),
        isFalse,
        reason: 'the harness rule does not excuse this row',
      );
      await nb.createPage();
      await nb.flush();
      await killAndRestart();
      await nb.open(s.id);
      final reload = boxIds(nb.current!.page);
      schedule.add('live ${live.length} boxes, reload ${reload.length}');
      expect(
        reload,
        containsAll([w.id, s.x.id]),
        reason: 'a reload has the box: the live/reload mismatch of seed 14',
      );
      dumpSchedule('lead (b)');
    });

    // The continuation on this path: a new edit before anything retries.
    test('a new edit saved while the copy stays listed, kill, restart: the copy\'s box, the other writer\'s box and the edit survive', () async {
      final s = await closedWithCopy();
      final w = noteBox(
        'written by the other writer',
        at: const Bounds(100, 100, 200, 40),
      );
      nb.syncHook = (point, p) async {
        if (point == 'original-read') {
          gate.beforeReadOnce = () async =>
              File(pathOf(s.id))
                  .writeAsStringSync(writePage(s.base.insertNode(w)));
        }
      };
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      await nb.open(s.id);
      final typed = nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      await nb.flush();
      await killAndRestart();
      await nb.open(s.id);
      expect(boxIds(nb.current!.page), containsAll([w.id, s.x.id, typed.id]));
    });
  });

  group('GPT lead (a): a passing failure that is not versionsPending', () {
    // The copy's merge is refused for a reason the runtime retries (a coordination
    // StorageBusy). While it lasts, the live page lacks the box and the harness's
    // rule does not excuse the row; when it clears, the next folder check merges.
    test('while it lasts: live lacks the box, the harness would flag it; once it clears, the next check converges', () async {
      final s = await closedWithCopy();
      gate.failReplace = StorageBusy(StorageBusyReason.coordination, [
        pathOf(s.id),
      ]);
      await nb.checkFile(s.copy);
      schedule.add('rows after the merge: ${rowsOf(s.id)}');
      expect(rowsOf(s.id).single, contains('Could not be merged'));
      await liveSettle(s.id);
      schedule.add(
        'rows after the live settle (busy still on): ${rowsOf(s.id)}, replaces ${gate.replaces}',
      );
      expect(rowsOf(s.id), hasLength(1));
      await nb.open(s.id);
      expect(boxIds(nb.current!.page), isNot(contains(s.x.id)));
      expect(
        harnessExcuses(s.id),
        isFalse,
        reason: 'the harness rule excuses only versionsPending',
      );
      await nb.createPage();
      // The condition clears: the retry transition is the folder check.
      gate.failReplace = null;
      await nb.checkFolders();
      await nb.flush();
      schedule.add('rows after the next folder check: ${rowsOf(s.id)}');
      expect(rowsOf(s.id), isEmpty, reason: 'retried and merged');
      expect(onDisk(s.id).node(s.x.id), isNotNull);
      expect(File(s.copy).existsSync(), isFalse);
      dumpSchedule('lead (a)');
    });

    test(
      'versionsPending is the one reason the harness excuses (the contrast)',
      () async {
        final s = await closedWithCopy();
        gate.failReplace = StorageBusy(StorageBusyReason.versionsPending, [
          pathOf(s.id),
        ]);
        await nb.checkFile(s.copy);
        expect(rowsOf(s.id).single, contains('versionsPending'));
        expect(harnessExcuses(s.id), isTrue);
      },
    );
  });
}
