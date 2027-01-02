// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A1 (run 2026-12-01-02, task 3): a conflict copy that is not merged yet is
// listed with what it waits for and what retries it (design
// 2026-12-01-02-t3-a1-reconcile, revision 3.1). Each test forces one row of the
// design's outcome table with the sync hook and the gate store, no sleeps.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart'
    show debugMarkDataless, debugUnmarkDataless;

import 'support/gate_store.dart';
import 'support/icloud_world.dart';
import 'support/notebook_folder.dart';
import 'support/pending_excuse.dart';
import 'support/raw_fields.dart';
import 'support/user_move.dart';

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

void main() {
  late GateStore gate;
  late Directory root;
  late Directory dir;
  late Directory rec;
  late Notebook nb;
  late ModuleRegistry modules;
  final sep = Platform.pathSeparator;

  Notebook makeNotebook() => Notebook(
    gate,
    modules,
    saveDelay: const Duration(hours: 1),
    recoveryDirectory: rec,
    backoffFirst: const Duration(hours: 1),
    folderCheckInterval: Duration.zero,
    copyRetireAfter: const Duration(hours: 1),
    leaveSaveLimit: const Duration(seconds: 5),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_a1r');
    dir = await Directory('${root.path}${sep}pages').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
    gate = GateStore(dir);
    nb = makeNotebook();
    await nb.load();
    await nb.flush();
  });

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(root);
  });

  BoxRecord noteBox(String text, {Bounds at = const Bounds(10, 10, 200, 40)}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    return commitBox(createBox(codec, at), codec, codec.decode(doc(text), 1));
  }

  String pathOf(String id) => '${dir.path}$sep$id.canvas';
  NotedPage onDisk(String id) => readPage(File(pathOf(id)).readAsStringSync());
  String? textOf(NotedPage p, String boxId) => switch (p.node(boxId)) {
    final BoxRecord b => b.snapshotText,
    _ => null,
  };

  List<PendingReconcile> pending() => nb.pendingReconcileForTest;
  PendingReconcile only() => pending().single;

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

  // The sync hook runs [body] the first [times] times [point] is reached.
  void onHook(
    String point,
    FutureOr<void> Function(String path) body, {
    int times = 1,
  }) {
    var left = times;
    nb.syncHook = (p, path) async {
      if (p == point && left > 0) {
        left--;
        await body(path);
      }
    };
  }

  // The state after the copy has merged: X is in the page with its own text.
  void expectMerged(({String id, BoxRecord x, String copy, NotedPage base}) s) {
    final page = onDisk(s.id);
    expect(
      textOf(page, s.x.id),
      s.x.snapshotText,
      reason: 'the copy\'s box is in the page, with its text',
    );
    expect(nb.unreadable.where((u) => u.path.contains(s.id)), isEmpty);
    expect(pending(), isEmpty);
    expect(File(s.copy).existsSync(), isFalse, reason: 'the copy retired');
  }

  String newerFormat(NotedPage p) =>
      writePage(p).replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99');

  group('R-1: a read-back that is another writer\'s valid page', () {
    test('typed transient, and the folder check merges it with no event for the copy', () async {
      final s = await closedWithCopy();
      final w = noteBox(
        'written by the other writer',
        at: const Bounds(100, 100, 200, 40),
      );
      var armed = true;
      nb.syncHook = (point, p) async {
        if (point == 'original-read' && armed) {
          armed = false;
          gate.beforeReadOnce = () async =>
              File(pathOf(s.id))
                  .writeAsStringSync(writePage(s.base.insertNode(w)));
        }
      };
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(p.triggers, {RetryOn.originalChanged, RetryOn.folderCheck});
      expect(p.ownedCopy, s.copy);
      expect(p.lastError, '_PassingFailure');
      expect(p.retries, 1);
      expect(nb.unreadable.single.path, s.copy, reason: 'a visible row');
      expect(onDisk(s.id).node(s.x.id), isNull);
      expect(onDisk(s.id).node(w.id), isNotNull);
      expect(File(s.copy).existsSync(), isTrue);
      await nb.checkFolders();
      expectMerged(s);
      expect(
        textOf(onDisk(s.id), w.id),
        w.snapshotText,
        reason: 'the other writer\'s box stays',
      );
    });

    test('the replacement between the publish and the read-back is the failure itself: a writer noted then does not excuse the item', () async {
      final s = await closedWithCopy();
      final w = noteBox(
        'written by the other writer',
        at: const Bounds(100, 100, 200, 40),
      );
      final writes = <OutsideWrite>[];
      var armed = true;
      nb.syncHook = (point, p) async {
        if (point == 'original-read' && armed) {
          armed = false;
          gate.beforeReadOnce = () async {
            File(pathOf(s.id))
                .writeAsStringSync(writePage(s.base.insertNode(w)));
            // As the reload harness logs it: with the notebook's counter at that moment.
            writes.add((
              path: normPath(pathOf(s.id)),
              life: 1,
              seq: nb.mergeAttemptSeqForTest,
            ));
          };
        }
      };
      await nb.checkFile(s.copy);
      final p = only();
      expect(writes, hasLength(1));
      expect(
        writes.single.seq,
        lessThan(p.failedSeq),
        reason: 'the write was made before the failure was recorded',
      );
      String? excuse() => pendingExcuseFailure(
        pageId: s.id,
        pending: [p],
        visibleRows: {normPath(s.copy)},
        life: 1,
        outsideWrites: writes,
        armedFaults: const [],
        stillEvicted: const {},
        onlyInReload: {'${s.x.id}@${s.x.rev}': s.x.snapshotText},
        copySnapshots: {
          normPath(s.copy): {'${s.x.id}@${s.x.rev}': s.x.snapshotText},
        },
      );
      expect(
        excuse(),
        contains('its cause is not in force'),
        reason:
            'if the folder check stopped retrying it, the harness must fail',
      );
      writes.add((
        path: normPath(pathOf(s.id)),
        life: 1,
        seq: nb.mergeAttemptSeqForTest,
      ));
      expect(
        excuse(),
        isNull,
        reason: 'a write after the failure does excuse it',
      );
    });

    test('the read-back is not a page, another page\'s, or a newer format: the original is bad, retried when it changes', () async {
      for (final bad in ['{ not json', 'newer', 'other']) {
        final s = await closedWithCopy();
        var armed = true;
        nb.syncHook = (point, p) async {
          if (point == 'original-read' && armed) {
            armed = false;
            gate.beforeReadOnce = () async {
              final text = switch (bad) {
                '{ not json' => bad,
                'newer' => newerFormat(s.base),
                _ => writePage(
                  NotedPage.create(
                    PageMeta.create(
                      id: 'other00000000001',
                      title: 'Other',
                      order: 0,
                    ),
                  ),
                ),
              };
              File(pathOf(s.id)).writeAsStringSync(text);
            };
          }
        };
        await nb.checkFile(s.copy);
        final p = only();
        expect(p.kind, PendingKind.permanent, reason: bad);
        expect(p.cause, PendingCause.originalBad, reason: bad);
        expect(p.triggers, {RetryOn.originalChanged});
        final retries = p.retries;
        await nb.checkFolders();
        expect(
          only().retries,
          retries,
          reason: 'not retried while the original is the same',
        );
        File(pathOf(s.id))
            .writeAsStringSync(writePage(s.base)); // a valid page returns
        await nb.checkFolders();
        expectMerged(s);
        gate.beforeReadOnce = null;
        // next round on a fresh page
        nb.syncHook = null;
      }
    });
  });

  group('permanent refusals', () {
    test('a merge that drops data: dropsData, retried only when the copy or the original changes', () async {
      final s = await closedWithCopy();
      var merges = 0;
      nb.conflictMergeHook = (merged) {
        merges++;
        return merged.removeNode(s.x.id);
      };
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.permanent);
      expect(p.cause, PendingCause.dropsData);
      expect(p.triggers, {RetryOn.copyChanged, RetryOn.originalChanged});
      expect(p.lastError, '_DropsData');
      expect(
        File(pathOf(s.id)).readAsStringSync(),
        writePage(s.base),
        reason: 'nothing was published',
      );
      await nb.checkFolders();
      await nb.checkFolders();
      expect(merges, 1, reason: 'the folder check does not retry it');
      nb.conflictMergeHook = null;
      File(pathOf(s.id)).writeAsStringSync(
        writePage(
          s.base.insertNode(
            noteBox('other', at: const Bounds(50, 50, 100, 40)),
          ),
        ),
      ); // the original changed
      await nb.filesChanged([pathOf(s.id)]);
      expectMerged(s);
      expect(merges, 1);
    });

    test('a refused merge that dropped data is retried when the watcher sees the original change (not only filesChanged)', () async {
      final s = await closedWithCopy();
      nb.conflictMergeHook = (merged) => merged.removeNode(s.x.id);
      await nb.checkFile(s.copy);
      expect(only().cause, PendingCause.dropsData);
      nb.conflictMergeHook = null;
      File(pathOf(s.id)).writeAsStringSync(
        writePage(
          s.base.insertNode(
            noteBox('other', at: const Bounds(50, 50, 100, 40)),
          ),
        ),
      );
      await nb.watcherLookForTest(pathOf(s.id));
      expectMerged(s);
    });

    test('the same when the path of the event has a backslash, as on Windows', () async {
      final s = await closedWithCopy();
      nb.conflictMergeHook = (merged) => merged.removeNode(s.x.id);
      await nb.checkFile(s.copy);
      nb.conflictMergeHook = null;
      final path = pathOf(s.id);
      final cut = path.lastIndexOf(RegExp(r'[\\/]'));
      // Only on Windows does it name the file itself; the copy waits for its name.
      await nb.watcherLookForTest(
        '${path.substring(0, cut)}\\${path.substring(cut + 1)}',
      );
      expectMerged(s);
    });

    test('a copy that changes is retried', () async {
      final s = await closedWithCopy();
      nb.conflictMergeHook = (merged) => merged.removeNode(s.x.id);
      await nb.checkFile(s.copy);
      expect(only().retries, 1);
      File(s.copy).writeAsStringSync(
        writePage(s.base.insertNode(s.x).insertNode(noteBox('more'))),
      );
      await nb.checkFile(s.copy);
      expect(only().retries, 2);
      expect(
        only().attempts,
        1,
        reason: 'the copy changed: the count of attempts starts again',
      );
    });

    test(
      'valid original, then malformed, then valid again: the copy merges',
      () async {
        final s = await closedWithCopy();
        onHook(
          'conflict-copy-closed',
          (_) => File(pathOf(s.id)).writeAsStringSync('{ not json'),
        );
        await nb.checkFile(s.copy);
        final p = only();
        expect(p.cause, PendingCause.originalBad);
        expect(p.triggers, {RetryOn.originalChanged});
        expect(File(pathOf(s.id)).readAsStringSync(), '{ not json');
        File(pathOf(s.id)).writeAsStringSync(writePage(s.base));
        await nb.filesChanged([pathOf(s.id)]); // the original-seen trigger
        expectMerged(s);
      },
    );

    test('an original whose stamp changed is looked at by the folder check, with no event', () async {
      final s = await closedWithCopy();
      onHook(
        'conflict-copy-closed',
        (_) => File(pathOf(s.id)).writeAsStringSync('{ not json'),
      );
      await nb.checkFile(s.copy);
      expect(only().cause, PendingCause.originalBad);
      await nb.checkFolders();
      expect(only().retries, 1, reason: 'same stamp: not retried');
      File(pathOf(s.id)).writeAsStringSync(writePage(s.base));
      await nb.checkFolders();
      expectMerged(s);
    });

    test('a copy that is not a page is not a conflict copy at all (the copy is a plain unreadable file)', () async {
      final s = await closedWithCopy();
      File(s.copy).writeAsStringSync('{ not json');
      await nb.checkFile(s.copy);
      expect(pending(), isEmpty);
    });
  });

  group('transient rows of the outcome table', () {
    test('the original is missing at the read: transient, then the copy is treated as the page (as a reload does)', () async {
      final s = await closedWithCopy();
      onHook('conflict-copy-closed', (_) => File(pathOf(s.id)).deleteSync());
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(p.lastError, 'PathNotFoundException');
      await nb.checkFolders();
      // What a restart does with the same two files.
      final after = (await nb.pendingRecovery()).entries.length;
      expect(
        pending(),
        isEmpty,
        reason: 'no longer waiting: the copy is the page now',
      );
      expect(after, 0);
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      expect(nb.unreadable.where((u) => u.path.contains(s.id)), isEmpty);
      expect(nb.tree.roots.any((r) => r.id == s.id), isTrue);
    });

    test('a read error of the original (not a missing file) is transient; once it reads, the copy merges', () async {
      final s = await closedWithCopy();
      final text = File(pathOf(s.id)).readAsStringSync();
      onHook('conflict-copy-closed', (_) {
        File(pathOf(s.id)).deleteSync();
        Directory(pathOf(s.id)).createSync();
      });
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.transient);
      await userDelete(Directory(pathOf(s.id)));
      File(pathOf(s.id)).writeAsStringSync(text);
      await nb.checkFolders();
      expectMerged(s);
    });

    test('the read-back is missing: transient', () async {
      final s = await closedWithCopy();
      onHook(
        'original-read',
        (_) =>
            gate.beforeReadOnce = () async => File(pathOf(s.id)).deleteSync(),
      );
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(p.lastError, 'PathNotFoundException');
      expect(File(s.copy).existsSync(), isTrue);
    });

    test('the read-back fails with an I/O error: transient, and the next check merges', () async {
      final s = await closedWithCopy();
      onHook(
        'original-read',
        (_) =>
            gate.beforeReadOnce = () async =>
                throw const FileSystemException('read failed'),
      );
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.transient);
      expect(only().lastError, 'FileSystemException');
      await nb.checkFolders();
      expectMerged(s);
    });

    test('the page files keep changing (five redo rounds): transient, and the next check merges', () async {
      final s = await closedWithCopy();
      var n = 0;
      onHook('original-read', (_) {
        n++;
        File(pathOf(s.id)).writeAsStringSync(
          writePage(
            s.base.insertNode(
              noteBox('changed $n', at: Bounds(20.0 * n, 400, 100, 40)),
            ),
          ),
        );
      }, times: 6);
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(p.lastError, '_PassingFailure');
      expect(n, greaterThanOrEqualTo(5));
      nb.syncHook = null;
      await nb.checkFolders();
      expectMerged(s);
    });

    for (final (name, error, kind) in [
      (
        'coordination',
        StorageBusy(StorageBusyReason.coordination, const []),
        PendingKind.transient,
      ),
      (
        'versionsPending',
        StorageBusy(StorageBusyReason.versionsPending, const []),
        PendingKind.versionsPending,
      ),
      (
        'an I/O error',
        const FileSystemException('disk said no'),
        PendingKind.transient,
      ),
    ]) {
      test(
        'the publish throws $name: $kind, retried at the folder check',
        () async {
          final s = await closedWithCopy();
          gate.failReplace = error;
          await nb.checkFile(s.copy);
          final p = only();
          expect(p.kind, kind);
          expect(p.triggers, {RetryOn.originalChanged, RetryOn.folderCheck});
          expect(p.cause, PendingCause.none);
          await nb.checkFolders();
          expect(only().retries, 2, reason: 'retried at every folder check');
          gate.failReplace = null;
          await nb.checkFolders();
          expectMerged(s);
        },
      );
    }

    test('the publish says the original is not downloaded: dataless, retried at the folder check once it is', () async {
      final s = await closedWithCopy();
      gate.failReplace = StorageBusy(StorageBusyReason.dataless, [
        pathOf(s.id),
      ]);
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.dataless);
      expect(p.waitsForOriginalDownload, isTrue);
      expect(p.triggers, {RetryOn.originalChanged, RetryOn.folderCheck});
      gate.failReplace = null;
      await nb.checkFolders();
      expectMerged(s);
    });

    test('the redo reads the copy again: not downloaded is stillDownloading, retried at the folder check', () async {
      final s = await closedWithCopy();
      onHook('original-read', (_) {
        File(pathOf(s.id))
            .writeAsStringSync(writePage(s.base.insertNode(noteBox('w'))));
        debugMarkDataless(s.copy);
      });
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.stillDownloading);
      expect(p.triggers, {RetryOn.copyChanged, RetryOn.folderCheck});
      debugUnmarkDataless(s.copy);
      await nb.checkFolders();
      expectMerged(s);
    });

    test('the redo reads the copy again: an invalid copy is copyBad, retried when the copy changes', () async {
      final s = await closedWithCopy();
      onHook('original-read', (_) {
        File(pathOf(s.id))
            .writeAsStringSync(writePage(s.base.insertNode(noteBox('w'))));
        File(s.copy).writeAsStringSync('{ not json');
      });
      await nb.checkFile(s.copy);
      final p = only();
      expect(p.kind, PendingKind.permanent);
      expect(p.cause, PendingCause.copyBad);
      expect(p.triggers, {RetryOn.copyChanged});
      await nb.checkFolders();
      expect(only().retries, 1, reason: 'the folder check does not retry it');
    });

    test(
      'the redo reads the copy again and it fails to read: transient',
      () async {
        final s = await closedWithCopy();
        onHook('original-read', (_) {
          File(pathOf(s.id))
              .writeAsStringSync(writePage(s.base.insertNode(noteBox('w'))));
          File(s.copy).deleteSync();
          Directory(s.copy).createSync();
        });
        await nb.checkFile(s.copy);
        expect(only().kind, PendingKind.transient);
        await userDelete(Directory(s.copy));
      },
    );

    test('the copy is not downloaded when it is re-read before the delete: stillDownloading, then it merges to nothing and retires', () async {
      final s = await closedWithCopy();
      onHook('copy-merged', (path) => debugMarkDataless(s.copy));
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.stillDownloading);
      expect(
        onDisk(s.id).node(s.x.id),
        isNotNull,
        reason: 'the page already holds it',
      );
      debugUnmarkDataless(s.copy);
      await nb.checkFolders();
      expectMerged(s);
    });

    test(
      'the copy changed before the delete: the merge is done again',
      () async {
        final s = await closedWithCopy();
        final y = noteBox(
          'later in the copy',
          at: const Bounds(300, 500, 200, 40),
        );
        onHook(
          'copy-merged',
          (_) => File(
            s.copy,
          ).writeAsStringSync(writePage(s.base.insertNode(s.x).insertNode(y))),
        );
        await nb.checkFile(s.copy);
        expect(pending(), isEmpty);
        final page = onDisk(s.id);
        expect(textOf(page, s.x.id), s.x.snapshotText);
        expect(textOf(page, y.id), y.snapshotText);
        expect(File(s.copy).existsSync(), isFalse);
      },
    );

    test('the original is deleted during the redo (its page file is gone): transient, then the copy is the page, as after a reload', () async {
      final s = await closedWithCopy();
      onHook('original-read', (_) => File(pathOf(s.id)).deleteSync());
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.transient);
      expect(
        only().lastError,
        anyOf('FormatException', 'PathNotFoundException'),
      );
      await nb.filesChanged([
        pathOf(s.id),
      ]); // the delete is seen (the sync client's event)
      await nb.checkFolders();
      expect(pending(), isEmpty);
      expect(nb.unreadable.where((u) => u.path.contains(s.id)), isEmpty);
      expect(
        File(s.copy).existsSync(),
        isTrue,
        reason: 'the copy is the page\'s file now',
      );
      expect(
        textOf(readPage(File(s.copy).readAsStringSync()), s.x.id),
        s.x.snapshotText,
      );
    });

    test('open page: a read-back that is not a page, or another page, or a newer format: the original is bad (0208), retried when it changes', () async {
      for (final bad in ['{ not json', 'newer', 'other']) {
        final s = await closedWithCopy();
        await nb.open(s.id);
        gate.beforeReadOnce = () async =>
            File(pathOf(s.id)).writeAsStringSync(switch (bad) {
              'newer' => newerFormat(s.base),
              'other' => writePage(NotedPage.create(PageMeta.create(id: 'other00000000001', title: 'Other', order: 0))),
              _ => bad,
            });
        await nb.checkFile(s.copy);
        final p = only();
        expect(p.kind, PendingKind.permanent, reason: bad);
        expect(p.cause, PendingCause.originalBad, reason: bad);
        expect(p.triggers, {RetryOn.originalChanged}, reason: bad);
        final retries = p.retries;
        await nb.checkFolders();
        expect(only().retries, retries, reason: '$bad: not retried by a plain folder check');
        File(pathOf(s.id)).writeAsStringSync(writePage(nb.current!.page));
        await nb.checkFolders();
        await nb.flush();
        expect(textOf(onDisk(s.id), s.x.id), s.x.snapshotText, reason: bad);
        expect(pending(), isEmpty, reason: bad);
        await nb.createPage(); // leave the page for the next round
      }
    });

    // R-5 of the 2026-12-20 data-integrity review.
    for (final open in [false, true]) {
      test('${open ? 'open' : 'closed'} page: a merge the page reader could not read back is refused: dropsData, not tried again', () async {
        final s = await closedWithCopy();
        final original = writePage(s.base.insertNode(nestedBox('deep', 'r-1', depth: 1)));
        File(pathOf(s.id)).writeAsStringSync(original);
        await nb.checkFile(pathOf(s.id));
        File(s.copy).writeAsStringSync(writePage(s.base.insertNode(nestedBox('deep', 'r-2'))));
        if (open) await nb.open(s.id);
        var merges = 0;
        nb.conflictMergeHook = (p) {
          merges++;
          return p;
        };
        await nb.checkFile(s.copy);
        final p = only();
        expect(p.kind, PendingKind.permanent);
        expect(p.cause, PendingCause.dropsData);
        expect(p.reason, contains('could not be read back'));
        await nb.checkFolders();
        await nb.flush();
        expect(merges, 1, reason: 'the same files give the same answer');
        expect(File(pathOf(s.id)).readAsStringSync(), original);
        expect(File(s.copy).existsSync(), isTrue);
      });
    }

    test('a redo the page reader could not read back is refused: three rounds, then parked, the entry kept', () async {
      final s = await closedWithCopy();
      File(s.copy).writeAsStringSync(writePage(s.base.insertNode(nestedBox('deep', 'r-2'))));
      await nb.checkFile(s.copy);
      expect(File(s.copy).existsSync(), isFalse);
      // Another writer's file holds its own version of the box.
      final theirs = writePage(s.base.insertNode(nestedBox('deep', 'r-1', depth: 1)));
      File(pathOf(s.id)).writeAsStringSync(theirs);
      for (var i = 0; i < 3; i++) {
        await nb.recheckConsumedCopiesForTest();
      }
      expect(nb.consumedCopiesForTest.values, [true], reason: 'parked');
      expect(File(pathOf(s.id)).readAsStringSync(), theirs);
      final kept = (await nb.recoveryStoreForTest!.list()).entries.single;
      expect((kept.page.node('deep')! as BoxRecord).rev, 'r-2');
      expect(nb.recoveryProblems.single, endsWith("can't be combined safely with the page; the page is unchanged, and the copy's changes are kept in recovery"));
    });

    test(
      'open page: a merge that would drop data is refused: dropsData',
      () async {
        final s = await closedWithCopy();
        await nb.open(s.id);
        nb.conflictMergeHook = (merged) => merged.removeNode(s.x.id);
        await nb.checkFile(s.copy);
        final p = only();
        expect(p.kind, PendingKind.permanent);
        expect(p.cause, PendingCause.dropsData);
        expect(nb.current!.page.node(s.x.id), isNull);
      },
    );

    test('the recovery keep fails before the delete: transient, the copy stays, and the next check retires it', () async {
      final s = await closedWithCopy();
      nb.recoveryStoreForTest!.hook = (p) async =>
          throw const FileSystemException('recovery is full');
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.transient);
      expect(
        File(s.copy).existsSync(),
        isTrue,
        reason: 'never deleted without the keep',
      );
      nb.recoveryStoreForTest!.hook = null;
      await nb.checkFolders();
      expectMerged(s);
    });
  });

  group('bounded convergence', () {
    test('a fault that lasts many ticks keeps the item transient and retried; the first tick after it clears holds X; the copy retires within the next ones', () async {
      final s = await closedWithCopy();
      gate.failReplace = StorageBusy(StorageBusyReason.coordination, const []);
      await nb.checkFile(s.copy);
      var last = only().retries;
      for (var tick = 0; tick < 12; tick++) {
        await nb.checkFolders();
        final p = only();
        expect(p.kind, PendingKind.transient, reason: 'never promoted');
        expect(p.retries, greaterThan(last), reason: 'tried at every tick');
        expect(
          nb.unreadable.single.path,
          s.copy,
          reason: 'a visible row names the copy',
        );
        last = p.retries;
      }
      gate.failReplace = null;
      await nb.checkFolders();
      expect(
        textOf(onDisk(s.id), s.x.id),
        s.x.snapshotText,
        reason: 'the page holds X after one tick',
      );
      for (var more = 0; more < 3 && pending().isNotEmpty; more++) {
        await nb.checkFolders();
      }
      expectMerged(s);
    });

    test('a new edit saved while the copy waits, kill, restart: the copy\'s box and the edit survive', () async {
      final s = await closedWithCopy();
      gate.failReplace = StorageBusy(StorageBusyReason.coordination, const []);
      await nb.checkFile(s.copy);
      expect(pending(), hasLength(1));
      gate.failReplace = null;
      await nb.open(s.id);
      final typed = nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      await nb.flush();
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      await nb.checkFolders();
      await nb.flush();
      final page = onDisk(s.id);
      expect(textOf(page, s.x.id), s.x.snapshotText);
      expect(page.node(typed.id), isNotNull);
    });
  });

  group('the harness rule on a real notebook (live lacks, reload has)', () {
    // The reload equivalence harness's check, on the state this notebook holds:
    // live lacks X while a transient item owns it; a restart merges it.
    test('excused only while the cause is in force; after convergence live equals the reload', () async {
      final s = await closedWithCopy();
      gate.failReplace = StorageBusy(StorageBusyReason.coordination, const []);
      await nb.checkFile(s.copy);
      final items = nb.pendingReconcileForTest;
      final rows = {for (final u in nb.unreadable) normPath(u.path)};
      final snapshot = readPage(File(s.copy).readAsStringSync());
      final snapshots = {
        normPath(s.copy): {
          for (final n in snapshot.nodes)
            if (n is BoxRecord) '${n.id}@${n.rev}': n.snapshotText,
        },
      };
      final live = {
        for (final n in onDisk(s.id).nodes)
          if (n is BoxRecord) '${n.id}@${n.rev}',
      };
      nb.dispose();
      gate.failReplace = null;
      nb = makeNotebook();
      await nb.load();
      await nb.checkFolders();
      await nb.flush();
      final reload = {
        for (final n in onDisk(s.id).nodes)
          if (n is BoxRecord) '${n.id}@${n.rev}': n.snapshotText,
      };
      final onlyInReload = {
        for (final k in reload.keys.toSet().difference(live)) k: reload[k]!,
      };
      expect(onlyInReload.keys, [
        '${s.x.id}@${s.x.rev}',
      ], reason: 'live lacked X, the reload has it');
      String? excuse({
        List<OutsideWrite> writes = const [],
        List<ArmedFault> faults = const [],
      }) => pendingExcuseFailure(
        pageId: s.id,
        pending: items,
        visibleRows: rows,
        life: 1,
        outsideWrites: writes,
        armedFaults: faults,
        stillEvicted: const {},
        onlyInReload: onlyInReload,
        copySnapshots: snapshots,
      );
      expect(
        excuse(),
        isNotNull,
        reason:
            'a failing retry with no armed fault and no writer is not excused',
      );
      expect(
        excuse(faults: [(path: normPath(pathOf(s.id)), type: 'StorageBusy')]),
        isNull,
      );
      expect(
        excuse(
          faults: [(path: normPath(pathOf(s.id)), type: 'FormatException')],
        ),
        isNotNull,
      );
      expect(
        excuse(
          writes: [
            (path: normPath(s.copy), life: 1, seq: items.single.attemptSeq),
          ],
        ),
        isNotNull,
        reason: 'a write made while the attempt ran is not a write after its failure',
      );
      expect(
        excuse(
          writes: [
            (path: normPath(s.copy), life: 1, seq: items.single.failedSeq),
          ],
        ),
        isNull,
      );
      expect(
        excuse(
          writes: [
            (path: normPath(s.copy), life: 1, seq: items.single.attemptSeq - 1),
          ],
        ),
        isNotNull,
      );
    });
  });

  group('the mutation rows of the design: the harness rule must fail a broken retry', () {
    // R-1's state, then the retry broken by a test-only switch. The live notebook
    // lacks X after the folder check; the rule (the function the reload harness
    // calls) must not excuse it: the only writer wrote before the failure.
    Future<
      ({
        PendingReconcile item,
        Set<String> rows,
        ({String id, BoxRecord x, String copy, NotedPage base}) s,
        List<OutsideWrite> writes,
      })
    >
    r1State() async {
      final s = await closedWithCopy();
      final w = noteBox(
        'written by the other writer',
        at: const Bounds(100, 100, 200, 40),
      );
      final writes = <OutsideWrite>[];
      var armed = true;
      nb.syncHook = (point, p) async {
        if (point == 'original-read' && armed) {
          armed = false;
          gate.beforeReadOnce = () async {
            File(pathOf(s.id))
                .writeAsStringSync(writePage(s.base.insertNode(w)));
            writes.add((
              path: normPath(pathOf(s.id)),
              life: 1,
              seq: nb.mergeAttemptSeqForTest,
            ));
          };
        }
      };
      await nb.checkFile(s.copy);
      await nb.checkFolders();
      await nb.checkFolders();
      return (
        item: only(),
        rows: {for (final u in nb.unreadable) normPath(u.path)},
        s: s,
        writes: writes,
      );
    }

    String? rule(
      ({
        PendingReconcile item,
        Set<String> rows,
        ({String id, BoxRecord x, String copy, NotedPage base}) s,
        List<OutsideWrite> writes,
      })
      r,
    ) => pendingExcuseFailure(
      pageId: r.s.id,
      pending: [r.item],
      visibleRows: r.rows,
      life: 1,
      outsideWrites: r.writes,
      armedFaults: const [],
      stillEvicted: const {},
      onlyInReload: {'${r.s.x.id}@${r.s.x.rev}': r.s.x.snapshotText},
      copySnapshots: {
        normPath(r.s.copy): {'${r.s.x.id}@${r.s.x.rev}': r.s.x.snapshotText},
      },
    );

    tearDown(() {
      Notebook.skipFolderCheckRetryForTest = false;
      Notebook.failEveryRetryForTest = false;
    });

    test('row 1: the folder check does not retry pending copies: live still lacks X and the rule fails', () async {
      Notebook.skipFolderCheckRetryForTest = true;
      final r = await r1State();
      expect(
        onDisk(r.s.id).node(r.s.x.id),
        isNull,
        reason: 'live lacks X after two folder checks',
      );
      expect(rule(r), contains('its cause is not in force'));
    });

    test('row 2: every retry throws a _PassingFailure and no outside writer comes after: the rule fails', () async {
      Notebook.failEveryRetryForTest = true;
      final r = await r1State();
      expect(r.item.lastError, '_PassingFailure');
      expect(
        r.item.retries,
        greaterThan(1),
        reason: 'it was retried, and failed each time',
      );
      expect(onDisk(r.s.id).node(r.s.x.id), isNull);
      expect(rule(r), contains('its cause is not in force'));
    });
  });

  // Run 2026-12-04-03, task 4 (design 2026-12-04-03-t4-copy-first-read): a
  // conflict copy whose first look ends early (the read throws, or it is not
  // downloaded) is listed, so the folder check retries it.
  bool isCopy(String path, String copy) => normPath(path) == normPath(copy);

  group('a copy whose first look ends early keeps a retry', () {

    // One-shot: [fault] is thrown by the read of [copy] (the hook at check-read).
    int faultHits = 0; // how often the read of the copy reached the hook
    void faultRead(String copy, Object Function() fault) {
      var armed = true;
      nb.syncHook = (p, path) async {
        if (armed && p == 'check-read' && isCopy(path, copy)) {
          armed = false;
          faultHits++;
          throw fault();
        }
      };
    }

    Future<void> restartAndEdit(String id) async {
      await nb.open(id);
      final typed = nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      await nb.flush();
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      await nb.checkFolders();
      await nb.flush();
      final page = onDisk(id);
      expect(page.node(typed.id), isNotNull, reason: 'the edit');
    }

    test('1. R1, the diagnosis\' reproduction: listed transient, merged by the next folder check', () async {
      final s = await closedWithCopy();
      faultRead(s.copy, () => const FileSystemException('read failed'));
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(p.triggers, contains(RetryOn.folderCheck));
      expect(nb.unreadable.map((u) => normPath(u.path)), contains(normPath(s.copy)));
      expect(onDisk(s.id).node(s.x.id), isNull, reason: 'P lacks X');
      await nb.checkFolders();
      expectMerged(s);
      await restartAndEdit(s.id);
      expect(textOf(onDisk(s.id), s.x.id), s.x.snapshotText, reason: 'X after the restart');
    });

    test('2. R1 with a busy reason, and R5: listed by kind, retried at the folder check', () async {
      final s = await closedWithCopy();
      faultRead(s.copy, () => StorageBusy(StorageBusyReason.versionsPending, [s.copy]));
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      expect(only().kind, PendingKind.versionsPending);
      await nb.checkFolders();
      expectMerged(s);

      final t = await closedWithCopy();
      faultRead(t.copy, () => StateError('a hook broke'));
      await nb.checkFile(t.copy);
      nb.syncHook = null;
      expect(only().kind, PendingKind.transient);
      expect(only().lastError, 'StateError');
      await nb.checkFolders();
      expectMerged(t);
    });

    test('3. R2 and R3, with no event and no scan in between: listed stillDownloading, merged by the folder check', () async {
      for (final point in ['check-start', 'check-read']) {
        final s = await closedWithCopy();
        var armed = true;
        nb.syncHook = (p, path) async {
          if (armed && p == point && isCopy(path, s.copy)) {
            armed = false;
            debugMarkDataless(s.copy);
          }
        };
        await nb.checkFile(s.copy);
        nb.syncHook = null;
        expect(only().kind, PendingKind.stillDownloading, reason: point);
        expect(only().triggers, {RetryOn.copyChanged, RetryOn.folderCheck}, reason: point);
        expect(onDisk(s.id).node(s.x.id), isNull, reason: point);
        debugUnmarkDataless(s.copy); // no event
        await nb.checkFolders();
        expectMerged(s);
      }
    });

    test('4. gone and removed: the row drops, nothing is merged, nothing recovered', () async {
      // The copy deleted before the retry.
      final s = await closedWithCopy();
      faultRead(s.copy, () => const FileSystemException('read failed'));
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      expect(only().kind, PendingKind.transient);
      File(s.copy).deleteSync();
      await nb.checkFolders();
      expect(pending(), isEmpty);
      expect(nb.unreadable.where((u) => u.path.contains(s.id)), isEmpty);
      expect(onDisk(s.id).node(s.x.id), isNull);

      // A standalone folder removed from disk: one folder check.
      final extra = await Directory('${root.path}${sep}extra').create();
      await nb.addStandaloneFolder(extra.path);
      final c1 = '${extra.path}${sep}zz-NOTED-MCP-0123456789abcdef.canvas';
      File(c1).writeAsStringSync('{}');
      faultRead(c1, () => const FileSystemException('read failed'));
      await nb.checkFile(c1);
      nb.syncHook = null;
      expect(only().kind, PendingKind.transient);
      await extra.delete(recursive: true);
      await nb.checkFolders();
      expect(pending(), isEmpty);
      expect(nb.unreadable.where((u) => u.path.contains('zz-NOTED')), isEmpty);

      // A binder folder removed from disk: `_binderGone` keeps the binder's
      // rows (it is "on another device"), so the row stays, idle, until the
      // folder is back or the binder is removed; nothing is merged or recovered.
      final work = await Directory('${root.path}${sep}work').create();
      final b = await nb.addBinder(work.path);
      final c2 = '${b.path}${sep}zz-NOTED-MCP-0123456789abcdef.canvas';
      File(c2).writeAsStringSync('{}');
      faultRead(c2, () => const FileSystemException('read failed'));
      await nb.checkFile(c2);
      nb.syncHook = null;
      expect(only().kind, PendingKind.transient);
      await userDelete(work, recursive: true);
      await nb.checkFolders();
      await nb.checkFolders();
      expect(only().kind, PendingKind.transient);
      await Directory(work.path).create();
      await nb.checkFolders();
      await nb.checkFolders();
      expect(pending(), isEmpty, reason: 'the folder is back: the copy is gone, the row drops');
      expect(Directory(rec.path).existsSync() ? Directory(rec.path).listSync() : const [], isEmpty, reason: 'no recovery entry');
    });

    test('5. no owner replaced, no page delisted', () async {
      var bump = 0;
      Future<void> hitByR1AndR2(String id, String file, String why) async {
        expect(nb.tree[id], isNotNull, reason: why);
        // A new mtime, so the stamp skip does not keep the read from the hook.
        File(file).setLastModifiedSync(DateTime.now().add(Duration(seconds: ++bump)));
        final hits = faultHits;
        faultRead(file, () => const FileSystemException('read failed'));
        await nb.checkFile(file);
        nb.syncHook = null;
        expect(faultHits, hits + 1, reason: '$why: the R1 fault was reached');
        expect(nb.tree[id], isNotNull, reason: '$why, R1: the page stays');
        expect(pending(), isEmpty, reason: '$why, R1');
        expect(nb.unreadable.where((u) => u.path.contains(id)), isEmpty, reason: '$why, R1');
        var armed = true;
        nb.syncHook = (p, path) async {
          if (armed && p == 'check-start' && isCopy(path, file)) {
            armed = false;
            debugMarkDataless(file);
          }
        };
        await nb.checkFile(file);
        nb.syncHook = null;
        debugUnmarkDataless(file);
        expect(nb.tree[id], isNotNull, reason: '$why, R2: the page stays');
        expect(pending(), isEmpty, reason: '$why, R2');
        expect(nb.unreadable.where((u) => u.path.contains(id)), isEmpty, reason: '$why, R2');
      }

      // (a) the copy became the page's file because its original is gone.
      final s = await closedWithCopy();
      await userDelete(File(pathOf(s.id)));
      await nb.checkFile(pathOf(s.id));
      await nb.checkFile(s.copy);
      await hitByR1AndR2(s.id, s.copy, 'promoted');

      // (b) a copy-named file the user chose for the page (<id> 2.canvas).
      final id = nb.currentId!;
      await nb.createPage();
      await nb.flush();
      final text = File(pathOf(id)).readAsStringSync();
      final chosen = '${dir.path}$sep$id 2.canvas';
      final dupe = '${dir.path}${sep}dupe.canvas';
      await userMove(File(pathOf(id)), dupe);
      await nb.checkFile(pathOf(id));
      await nb.checkFile(dupe);
      File(chosen).writeAsStringSync(text);
      await nb.checkFile(chosen);
      await nb.adoptUnlistedPageFile(chosen, id);
      await hitByR1AndR2(id, chosen, 'chosen');
    });

    test('5c. a chosen file whose page entry is gone is still no copy to list (the _adoptedFiles clause)', () async {
      final id = nb.currentId!;
      await nb.createPage();
      await nb.flush();
      final text = File(pathOf(id)).readAsStringSync();
      final chosen = '${dir.path}$sep$id 2.canvas';
      final dupe = '${dir.path}${sep}dupe.canvas';
      await userMove(File(pathOf(id)), dupe);
      await nb.checkFile(pathOf(id));
      await nb.checkFile(dupe);
      File(chosen).writeAsStringSync(text);
      await nb.checkFile(chosen);
      await nb.adoptUnlistedPageFile(chosen, id);
      // The chosen file is seen gone once (the choice is kept until a later check
      // finds it still gone), then it is back, and its first look fails.
      await userDelete(File(chosen));
      await nb.checkFile(chosen);
      File(chosen).writeAsStringSync(text);
      final hits = faultHits;
      faultRead(chosen, () => const FileSystemException('read failed'));
      await nb.checkFile(chosen);
      nb.syncHook = null;
      expect(faultHits, hits + 1, reason: 'the fault was reached');
      expect(pending(), isEmpty);
      expect(nb.unreadable.where((u) => u.path.contains(' 2.canvas')), isEmpty);
    });

    test('8. an R5 that recurs on the retry does not stop the rest of the folder check', () async {
      final s = await closedWithCopy();
      final t = await closedWithCopy();
      // s is listed first, so it is retried first; its read throws every time.
      nb.syncHook = (p, path) async {
        if (p == 'check-read' && isCopy(path, s.copy)) throw StateError('every time');
      };
      await nb.checkFile(s.copy);
      expect(pending(), hasLength(1));
      faultRead(t.copy, () => StateError('once'));
      final both = nb.syncHook!;
      nb.syncHook = (p, path) async {
        await both(p, path);
        if (p == 'check-read' && isCopy(path, s.copy)) throw StateError('every time');
      };
      await nb.checkFile(t.copy);
      expect(pending(), hasLength(2));
      await nb.checkFolders();
      expect(textOf(onDisk(t.id), t.x.id), t.x.snapshotText, reason: 't is merged by the same check');
      expect(File(t.copy).existsSync(), isFalse);
      expect(pending().single.ownedCopy, s.copy, reason: 's is still listed, retried again later');
    });

    test('2b. R4: a copy that is not UTF-8 is copyBad, retried when it changes, not at the folder check', () async {
      final s = await closedWithCopy();
      final good = File(s.copy).readAsStringSync();
      File(s.copy).writeAsBytesSync([0xff, 0xfe, 0x80]);
      var reads = 0;
      nb.syncHook = (p, path) async {
        if (p == 'check-read' && isCopy(path, s.copy)) reads++;
      };
      await nb.checkFile(s.copy);
      expect(reads, 1);
      expect(only().kind, PendingKind.permanent);
      expect(only().cause, PendingCause.copyBad);
      expect(only().triggers, {RetryOn.copyChanged});
      await nb.checkFolders();
      await nb.checkFolders();
      expect(reads, 1, reason: 'the folder check does not read it again');
      File(s.copy).writeAsStringSync(good); // the copy changes
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      expectMerged(s);
    });

    test('5b. an existing row is not replaced: a copy of a page that is not downloaded, and a row of this change', () async {
      String? reasonOf(String path) => nb.unreadable.where((u) => normPath(u.path) == normPath(path)).map((u) => u.reason).firstOrNull;
      // A row this change made (transient) is not replaced by a later R2.
      final t = await closedWithCopy();
      faultRead(t.copy, () => const FileSystemException('read failed'));
      await nb.checkFile(t.copy);
      var armed = true;
      nb.syncHook = (p, path) async {
        if (armed && p == 'check-start' && isCopy(path, t.copy)) {
          armed = false;
          debugMarkDataless(t.copy);
        }
      };
      final seq = only().attemptSeq;
      await nb.checkFile(t.copy);
      nb.syncHook = null;
      debugUnmarkDataless(t.copy);
      expect(only().kind, PendingKind.transient);
      expect(only().attemptSeq, seq, reason: 'not replaced');
      await nb.checkFolders();
      expectMerged(t);

      final s = await closedWithCopy();
      debugMarkDataless(pathOf(s.id));
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.dataless);
      final before = reasonOf(s.copy);
      faultRead(s.copy, () => const FileSystemException('read failed'));
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      expect(only().kind, PendingKind.dataless, reason: 'the typed state is unchanged');
      expect(reasonOf(s.copy), before);
      debugUnmarkDataless(pathOf(s.id));
    });
  });

  group('a copy listed in a locked root', () {
    late IcloudWorld w;
    setUp(() async {
      w = IcloudWorld();
      await w.init();
    });
    tearDown(() => w.dispose());

    test('6. kept while the root is locked, merged once the self-test passes (no event for the copy)', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final hnb = w.notebook(f, pages: home);
      await hnb.load();
      final extra = await Directory(w.path('extra')).create();
      final store = PageStore(extra);
      final base = NotedPage.create(PageMeta.create(id: 'q1', title: 'Q', order: 5));
      await store.saveNew(base);
      await hnb.addStandaloneFolder(extra.path);
      expect((hnb.tree['q1'] != null), isTrue);
      final codec = modules.codecs.codecFor('noted.note')!;
      final x = commitBox(createBox(codec, const Bounds(300, 300, 200, 40)), codec, codec.decode(doc('only in the copy'), 1));
      final copy = '${extra.path}${sep}q1-NOTED-MCP-0123456789abcdef.canvas';
      File(copy).writeAsStringSync(writePage(base.insertNode(x)));
      f.onRootWritable!(w.drive.path, false); // the self-test has not passed
      var armed = true;
      hnb.syncHook = (p, path) async {
        if (armed && p == 'check-start' && isCopy(path, copy)) {
          armed = false;
          debugMarkDataless(copy);
        }
      };
      await hnb.checkFile(copy);
      hnb.syncHook = null;
      debugUnmarkDataless(copy); // materialised, no event
      expect(hnb.pendingReconcileForTest.single.kind, PendingKind.stillDownloading);
      await hnb.checkFolders();
      await hnb.checkFolders();
      expect(hnb.pendingReconcileForTest.single.kind, PendingKind.stillDownloading, reason: 'kept while locked');
      expect(File(copy).existsSync(), isTrue);
      expect(readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id), isNull);
      f.onRootWritable!(w.drive.path, true); // the self-test passes
      await waitFor(() {
        try {
          return readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id) != null;
        } on FileSystemException {
          return false; // mid-replace
        }
      }, what: 'the copy to merge');
      await waitFor(() => hnb.pendingReconcileForTest.isEmpty && !File(copy).existsSync(), what: 'the copy to retire');
    });

    test('6b. a copy listed copyBad, repaired while the root is locked, is merged once the self-test passes', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final hnb = w.notebook(f, pages: home);
      await hnb.load();
      final extra = await Directory(w.path('extra')).create();
      final store = PageStore(extra);
      final base = NotedPage.create(PageMeta.create(id: 'q1', title: 'Q', order: 5));
      await store.saveNew(base);
      await hnb.addStandaloneFolder(extra.path);
      final codec = modules.codecs.codecFor('noted.note')!;
      final x = commitBox(createBox(codec, const Bounds(300, 300, 200, 40)), codec, codec.decode(doc('only in the copy'), 1));
      final copy = '${extra.path}${sep}q1-NOTED-MCP-0123456789abcdef.canvas';
      File(copy).writeAsBytesSync([0xff, 0xfe, 0x80]);
      f.onRootWritable!(w.drive.path, false); // the self-test has not passed
      await hnb.checkFile(copy);
      expect(hnb.pendingReconcileForTest.single.cause, PendingCause.copyBad);
      File(copy).writeAsStringSync(writePage(base.insertNode(x))); // repaired
      await hnb.checkFile(copy); // its change event, still locked
      expect(hnb.pendingReconcileForTest.single.kind, PendingKind.transient, reason: 'waits for the unlock');
      expect(readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id), isNull);
      f.onRootWritable!(w.drive.path, true);
      await waitFor(() {
        try {
          return readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id) != null;
        } on FileSystemException {
          return false; // mid-replace
        }
      }, what: 'the copy to merge');
      await waitFor(() => hnb.pendingReconcileForTest.isEmpty && !File(copy).existsSync(), what: 'the copy to retire');
    });

    test('t3-9. a readable copy first checked while the root is locked is transient, not a duplicate; merged once writable', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final hnb = w.notebook(f, pages: home);
      await hnb.load();
      final extra = await Directory(w.path('extra')).create();
      final store = PageStore(extra);
      final base = NotedPage.create(PageMeta.create(id: 'q1', title: 'Q', order: 5));
      await store.saveNew(base);
      await hnb.addStandaloneFolder(extra.path);
      final codec = modules.codecs.codecFor('noted.note')!;
      final x = commitBox(createBox(codec, const Bounds(300, 300, 200, 40)), codec, codec.decode(doc('only in the copy'), 1));
      final copy = '${extra.path}${sep}q1-NOTED-MCP-0123456789abcdef.canvas';
      File(copy).writeAsStringSync(writePage(base.insertNode(x)));
      f.onRootWritable!(w.drive.path, false); // the self-test has not passed
      await hnb.checkFile(copy);
      expect(hnb.pendingReconcileForTest.single.kind, PendingKind.transient);
      expect(hnb.unreadable.where((u) => u.path == copy).single.reason, isNot(startsWith('duplicate page id')));
      expect(readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id), isNull);
      f.onRootWritable!(w.drive.path, true);
      await hnb.checkFolders();
      await waitFor(() {
        try {
          return readPage(File(store.pathFor('q1')).readAsStringSync()).node(x.id) != null;
        } on FileSystemException {
          return false; // mid-replace
        }
      }, what: 'the copy to merge');
      await waitFor(() => hnb.pendingReconcileForTest.isEmpty && !File(copy).existsSync(), what: 'the copy to retire');
    });

    test('t3-9c. control: a copy-named file with no original in a locked root is listed as a page', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final hnb = w.notebook(f, pages: home);
      await hnb.load();
      final extra = await Directory(w.path('extra')).create();
      await hnb.addStandaloneFolder(extra.path);
      final lone = NotedPage.create(PageMeta.create(id: 'q2', title: 'Q2', order: 6));
      final copy = '${extra.path}${sep}q2-NOTED-MCP-0123456789abcdef.canvas';
      File(copy).writeAsStringSync(writePage(lone));
      f.onRootWritable!(w.drive.path, false);
      await hnb.checkFile(copy);
      expect(hnb.tree['q2'], isNotNull);
      expect(hnb.pendingReconcileForTest, isEmpty);
    });
  });

  // Run 2026-12-05-01, task 3: a conflict copy whose original can't be told is
  // kept pending, never merged as the page (design t3-copy-uncertain-original).
  group('t3: a copy whose original can not be told', () {
    int faults = 0;
    tearDown(() {
      storedReadObserver = null;
      faults = 0;
    });

    // The next read of [p] by the stored reader meets [fault] (one-shot).
    void faultNextRead(String p, void Function() fault) {
      var armed = true;
      storedReadObserver = (path) {
        if (armed && normPath(path) == normPath(p)) {
          armed = false;
          faults++;
          fault();
        }
      };
    }

    String copyNamed(String id) => '${dir.path}$sep$id-icloud-0123abcd.canvas';

    // Page [id] open, P = base + Y on disk, C = base + X.
    Future<({String id, BoxRecord x, BoxRecord y, String copy, String p, NotedPage base})> openWithCopy({bool open = true}) async {
      final id = nb.currentId!;
      if (!open) {
        await nb.createPage();
      }
      await nb.flush();
      final base = onDisk(id);
      final x = noteBox('only in the copy', at: const Bounds(300, 300, 200, 40));
      final y = noteBox('only in the page', at: const Bounds(100, 300, 200, 40));
      File(pathOf(id)).writeAsStringSync(writePage(base.insertNode(y)));
      final copy = copyNamed(id);
      File(copy).writeAsStringSync(writePage(base.insertNode(x)));
      return (id: id, x: x, y: y, copy: copy, p: pathOf(id), base: base);
    }

    bool onScreen(String boxId) => nb.current!.page.node(boxId) != null;

    // One kind of fault for the next read of P: what the read meets, and the
    // text P holds again afterwards.
    Map<String, void Function(String p, String good)> kinds() => {
      'partial (empty bytes)': (p, good) => File(p).writeAsBytesSync(const []),
      'not UTF-8': (p, good) => File(p).writeAsBytesSync(const [0xff, 0xfe, 0x80]),
      'newer format': (p, good) => File(p).writeAsStringSync(good.replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99')),
      'read throws': (p, good) => throw FileSystemException('read failed', p),
      'not downloaded': (p, good) {
        debugMarkDataless(p);
        throw FileSystemException('evicted', p);
      },
    };

    test('1. Codex reproduction: an open page, the original read as empty once: the copy is kept, then merged', () async {
      final s = await openWithCopy();
      final good = File(s.p).readAsStringSync();
      faultNextRead(s.p, () => File(s.p).writeAsBytesSync(const []));
      await nb.checkFile(s.copy);
      storedReadObserver = null;
      expect(faults, 1);
      File(s.p).writeAsStringSync(good);
      expect(onScreen(s.x.id), isFalse, reason: 'X is not installed as the page');
      expect(File(s.copy).existsSync(), isTrue);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(normPath(p.originalPath!), normPath(s.p));
      await nb.checkFile(s.p);
      expect(onScreen(s.y.id), isTrue, reason: 'Y on screen');
      await nb.checkFolders();
      expect(onScreen(s.x.id) && onScreen(s.y.id), isTrue);
      expect(File(s.copy).existsSync(), isFalse);
      expect(pending(), isEmpty);
      final kept = (await nb.recoveryStoreForTest!.list()).entries.where((e) => e.page.node(s.x.id) != null);
      expect(kept, isNotEmpty, reason: 'recovery holds the copy\'s bytes');
      await nb.flush();
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      await nb.checkFolders();
      await nb.flush();
      expect(onDisk(s.id).node(s.x.id), isNotNull);
      expect(onDisk(s.id).node(s.y.id), isNotNull);
    });

    test('2. uncertain kinds keep the copy transient and never reach _mergeOpen', () async {
      for (final e in kinds().entries) {
        final s = await openWithCopy();
        final good = File(s.p).readAsStringSync();
        faultNextRead(s.p, () => e.value(s.p, good));
        await nb.checkFile(s.copy);
        storedReadObserver = null;
        debugUnmarkDataless(s.p);
        expect(faults, 1, reason: e.key);
        File(s.p).writeAsStringSync(good);
        expect(onScreen(s.x.id), isFalse, reason: e.key);
        expect(File(s.copy).existsSync(), isTrue, reason: e.key);
        expect(only().kind, PendingKind.transient, reason: e.key);
        await nb.checkFile(s.p);
        await nb.checkFolders();
        expect(onScreen(s.x.id), isTrue, reason: '${e.key}: merged later');
        expect(pending(), isEmpty, reason: e.key);
        faults = 0;
        await nb.flush();
        await nb.createPage(); // leave the page for the next round
      }
    });

    test('2c. control: a not-downloaded (iCloud stub) original is still the dataless kind', () async {
      final s = await openWithCopy();
      debugMarkDataless(s.p);
      await nb.checkFile(s.copy);
      debugUnmarkDataless(s.p);
      expect(only().kind, PendingKind.dataless);
    });

    test('3. backstop: a lookup that gave none while the own file is there keeps the copy; the own file back merges it', () async {
      final s = await openWithCopy();
      nb.lookupNoOriginalForTest = (path) => normPath(path) == normPath(s.copy);
      await nb.checkFile(s.copy);
      expect(onScreen(s.x.id), isFalse);
      expect(only().kind, PendingKind.transient);
      await nb.checkFile(s.p);
      expect(onScreen(s.y.id), isTrue);
      expect(File(s.copy).existsSync(), isTrue);
      nb.lookupNoOriginalForTest = null;
      await nb.checkFolders();
      expect(onScreen(s.x.id), isTrue);
      expect(File(s.copy).existsSync(), isFalse);
    });

    test('3b. backstop: the own file absent (deleted, renamed back by a sync client)', () async {
      final s = await openWithCopy();
      final text = File(s.p).readAsStringSync();
      await userDelete(File(s.p));
      await nb.checkFile(s.copy);
      expect(onScreen(s.x.id), isFalse, reason: 'the copy is not the page');
      expect(only().kind, PendingKind.transient);
      File(s.p).writeAsStringSync(text);
      await nb.checkFile(s.p);
      await nb.checkFolders();
      expect(onScreen(s.x.id), isTrue);
      expect(onScreen(s.y.id), isTrue);
      expect(File(s.copy).existsSync(), isFalse);
      expect(pending(), isEmpty);
    });

    test('3c. backstop: a copyBad row of a copy that parses now becomes transient; the own file back merges it', () async {
      final s = await openWithCopy();
      final text = File(s.p).readAsStringSync();
      final goodCopy = File(s.copy).readAsStringSync();
      await userDelete(File(s.p));
      File(s.copy).writeAsBytesSync(const [0xff, 0xfe, 0x80]);
      await nb.checkFile(s.copy);
      expect(only().cause, PendingCause.copyBad);
      File(s.copy).writeAsStringSync(goodCopy);
      File(s.copy).setLastModifiedSync(DateTime.now().add(const Duration(seconds: 5)));
      await nb.checkFile(s.copy);
      expect(only().kind, PendingKind.transient, reason: 'the stale copyBad row is replaced');
      File(s.p).writeAsStringSync(text);
      await nb.checkFile(s.p);
      await nb.checkFolders();
      expect(onScreen(s.x.id), isTrue);
      expect(File(s.copy).existsSync(), isFalse);
      expect(pending(), isEmpty);
    });

    test('6b (control). restart while the original is unreadable: the page is shown from the copy; repairing the original gives it back', () async {
      final s = await closedWithCopy();
      final good = File(pathOf(s.id)).readAsStringSync();
      File(pathOf(s.id)).writeAsStringSync('{oops');
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      expect(nb.tree[s.id], isNotNull, reason: 'shown from the copy');
      expect(nb.unreadable.where((u) => normPath(u.path) == normPath(s.copy)), isEmpty);
      File(pathOf(s.id)).writeAsStringSync(good); // repaired, no copy event
      await nb.checkFile(pathOf(s.id));
      await nb.checkFolders();
      await nb.flush();
      expect(textOf(onDisk(s.id), s.x.id), s.x.snapshotText, reason: 'the copy is merged into the original');
      expect(nb.tree[s.id], isNotNull);
    });

    test('4. backstop: a same-id file not named after the own file is a duplicate, no pending state', () async {
      final id = nb.currentId!;
      await nb.flush();
      nb.dispose();
      // The page's file is named Foo.canvas, not <id>.canvas.
      final foo = '${dir.path}${sep}Foo.canvas';
      await userMove(File(pathOf(id)), foo);
      nb = makeNotebook();
      await nb.load();
      await nb.open(id);
      final other = '${dir.path}$sep$id 2.canvas';
      File(other).writeAsStringSync(File(foo).readAsStringSync());
      await nb.checkFile(other);
      UnreadablePage row() => nb.unreadable.firstWhere((u) => normPath(u.path) == normPath(other));
      expect(row().reason, startsWith('duplicate page id'));
      expect(pending(), isEmpty);
      expect(File(other).existsSync(), isTrue);
      nb.dispose();
      nb = makeNotebook();
      await nb.load();
      // A reload lists one of the two files as the page's duplicate, and nothing is pending.
      expect(nb.unreadable.where((u) => u.reason.startsWith('duplicate page id')), hasLength(1));
      expect(pending(), isEmpty);
    });

    test('5. a closed page: the copy is transient, not a duplicate row; the folder check merges it', () async {
      final s = await closedWithCopy();
      final good = File(pathOf(s.id)).readAsStringSync();
      faultNextRead(pathOf(s.id), () => File(pathOf(s.id)).writeAsBytesSync(const []));
      await nb.checkFile(s.copy);
      storedReadObserver = null;
      File(pathOf(s.id)).writeAsStringSync(good);
      expect(faults, 1);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(nb.unreadable.where((u) => normPath(u.path) == normPath(s.copy)).single.reason, isNot(startsWith('duplicate page id')));
      await nb.checkFolders();
      expectMerged(s);
    });

    test('6. a page registered at a copy-named file (0215): kept in the tree, nothing listed; the original reading gives it back', () async {
      final s = await closedWithCopy();
      final good = File(pathOf(s.id)).readAsStringSync();
      await userDelete(File(pathOf(s.id)));
      await nb.checkFile(pathOf(s.id));
      await nb.checkFile(s.copy); // the page is shown from the copy
      expect(nb.tree[s.id], isNotNull);
      File(pathOf(s.id)).writeAsStringSync(good);
      File(s.copy).setLastModifiedSync(DateTime.now().add(const Duration(seconds: 5)));
      faultNextRead(pathOf(s.id), () => File(pathOf(s.id)).writeAsBytesSync(const []));
      await nb.checkFile(s.copy);
      storedReadObserver = null;
      File(pathOf(s.id)).writeAsStringSync(good);
      expect(faults, 1);
      expect(nb.tree[s.id], isNotNull, reason: 'the page stays in the tree');
      expect(nb.unreadable.where((u) => normPath(u.path) == normPath(s.copy)), isEmpty, reason: 'nothing listed');
      expect(pending(), isEmpty);
      await nb.checkFile(pathOf(s.id));
      await nb.checkFolders();
      await nb.flush();
      expect(textOf(onDisk(s.id), s.x.id), s.x.snapshotText, reason: 'given back, with the copy merged');
      expect(nb.tree[s.id], isNotNull);
    });

    test('7. the re-lookup after a source change finds the original uncertain: transient with its path', () async {
      final s = await closedWithCopy();
      var once = true;
      nb.syncHook = (point, path) async {
        if (point != 'copy-merged' || !once) return;
        once = false;
        // The copy changes after the merge read it, and the next look at the
        // original fails.
        File(s.copy).writeAsStringSync(writePage(s.base.insertNode(s.x).insertNode(noteBox('more', at: const Bounds(50, 50, 100, 40)))));
        faultNextRead(pathOf(s.id), () => throw FileSystemException('read failed', pathOf(s.id)));
      };
      await nb.checkFile(s.copy);
      nb.syncHook = null;
      storedReadObserver = null;
      expect(faults, 1);
      final p = only();
      expect(p.kind, PendingKind.transient);
      expect(normPath(p.originalPath!), normPath(pathOf(s.id)));
      await nb.checkFolders();
      expect(pending(), isEmpty);
      expect(File(s.copy).existsSync(), isFalse);
    });

    test('8. a held page\'s copy with the original uncertain: transient, merged once the hold lets go', () async {
      final s = await closedWithCopy();
      nb.holdDeleteForTest(s.id);
      final good = File(pathOf(s.id)).readAsStringSync();
      faultNextRead(pathOf(s.id), () => File(pathOf(s.id)).writeAsBytesSync(const []));
      await nb.checkFile(s.copy);
      storedReadObserver = null;
      File(pathOf(s.id)).writeAsStringSync(good);
      expect(faults, 1);
      expect(only().kind, PendingKind.transient);
      expect(File(s.copy).existsSync(), isTrue);
      expect(nb.deferralsForTest(s.id).map(normPath), contains(normPath(s.copy)), reason: 'recorded for the drain');
      nb.holdDeleteForTest(s.id, hold: false);
      await nb.drainAfterDeleteForTest();
      await nb.checkFolders();
      expectMerged(s);
    });
  });

  // Area-2 2026-12-21, R-3.
  test('a page replaced at copy-merged by one without the unreadable record of the copy: nothing is lost, nothing is tried forever', () async {
    final s = await closedWithCopy();
    final x = withRawRecords(s.x, '[$newerRecord]');
    File(s.copy).writeAsStringSync(writePage(s.base.insertNode(x)));
    var merges = 0;
    var rechecks = 0; // a redo has no copy file, so it never reaches copy-merged
    nb.syncHook = (point, path) async {
      if (point == 'copy-recheck') rechecks++;
      if (point != 'copy-merged') return;
      merges++;
      if (merges > 1) return;
      File(pathOf(s.id)).writeAsStringSync(writePage(s.base.insertNode(s.x)));
    };
    await nb.checkFile(s.copy);
    for (var i = 0; i < 5; i++) {
      await nb.checkFolders();
      await nb.recheckConsumedCopiesForTest();
    }
    expect(merges, greaterThan(0));
    expect(rechecks, 3, reason: 'three rounds, then parked');
    final tried = merges;
    // The record is in the copy or in its entry, once, and on no written page.
    final entries = (await nb.recoveryStoreForTest!.list()).entries;
    final kept = [
      if (File(s.copy).existsSync()) rawRecords(File(s.copy), s.x.id),
      for (final e in entries) rawRecordsOf(e.page, s.x.id),
    ];
    expect(kept, ['[$newerRecord]']);
    expect(textOf(onDisk(s.id), s.x.id), s.x.snapshotText);
    await nb.checkFolders();
    await nb.recheckConsumedCopiesForTest();
    expect(merges, tried, reason: 'not tried again until a file changes');
    expect(rechecks, 3, reason: 'parked: a forced recheck stops before the file is read');
    // Every refusal ends here, so the line names no cause.
    expect(nb.recoveryProblems.single, endsWith("can't be combined safely with the page; the page is unchanged, and the copy's changes are kept in recovery"));
  });
}
