// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// B10 (run 2026-12-03-01, task 3): a pending or held delete keeps its page's id
// from other files (design `2026-12-01-02-t6-promotion-delete-hold`, revision 4).
// Page P is deleted from file B; another file A holds P's id. While the delete
// can be undone A is neither registered nor promoted as P, nothing writes A, and
// Undo puts P back at B. Set-up (i): B is a chosen file, A is `<id>.canvas`.
// Set-up (ii): B is `<id>.canvas`, A has another name. Tests are numbered as in
// the note; each fails without the change unless it is labelled a guard.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/held_reads.dart';
import 'support/io_trace.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/user_move.dart';

const markP = 'MARK_P_pre_delete';
const markA = 'MARK_A_duplicate_content';
const markY = 'MARK_Y_file_put_at_B';
const markA2 = 'MARK_A_second_change';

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

// A store that can refuse the publish of a restore or fail the delete of a page.
class _Store extends PageStore {
  _Store(super.directory);
  final Set<String> failNew = {};
  final Set<String> failDelete = {};
  void Function(String id)? onDelete;

  @override
  Future<bool> saveNewText(
    NotedPage page,
    String text, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) async {
    if (failNew.contains(page.id)) {
      throw const FileSystemException('destination gone');
    }
    return super.saveNewText(
      page,
      text,
      beforePublish: beforePublish,
      onPublishStamp: onPublishStamp,
      at: at,
      stillAllowed: stillAllowed,
      expect: expect,
    );
  }

  @override
  Future<DeleteResult> deleteIfUnchanged(
    String pageId,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    Future<void> Function()? beforeDelete,
    void Function()? beforeRestore,
    void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    CoordinationCheck? expect,
  }) {
    onDelete?.call(pageId);
    if (failDelete.contains(pageId)) {
      throw const FileSystemException('source gone');
    }
    return super.deleteIfUnchanged(
      pageId,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforeDelete: beforeDelete,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      expect: expect,
    );
  }
}

class _W {
  _W(this.nb, this.p, this.a, this.b, this.aText, this.store);
  Notebook nb;
  final String p, a, b;
  final String aText;
  final _Store store;
}

void main() {
  final sep = Platform.pathSeparator;
  late Directory root;
  late Directory dir;
  late Directory rec;
  late Directory app;
  late ModuleRegistry modules;
  late List<Notebook> made;
  Future<void> Function(String, String)? hook;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_b10hold');
    dir = await Directory('${root.path}${sep}pages').create();
    app = await Directory('${root.path}${sep}app').create();
    rec = Directory('${root.path}${sep}rec');
    modules = buildModules();
    made = [];
    hook = null;
  });

  tearDown(() async {
    listOrderForTest = null;
    for (final n in made) {
      if (!n.disposedForTest) n.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook launch(PageStore st, {bool recovery = true, Duration? leaveLimit}) {
    final nb = Notebook(
      st,
      modules,
      saveDelay: const Duration(hours: 1),
      leaveSaveLimit: leaveLimit ?? const Duration(seconds: 5),
      recoveryDirectory: recovery ? rec : null,
      bindersFile: recovery ? File('${app.path}${sep}binders.json') : null,
      folderCheckInterval: Duration.zero,
    );
    nb.syncHook = (point, path) async => hook?.call(point, path);
    made.add(nb);
    return nb;
  }

  // A real reload: the notebook goes away without a quit and a fresh one loads the folder.
  Future<Notebook> reload(Notebook old) async {
    if (!old.disposedForTest) old.dispose();
    final fresh = launch(_Store(Directory(dir.path)));
    await fresh.load();
    return fresh;
  }

  NotedPage pageWith(NotedPage base, String text, {double y = 10}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(
      createBox(codec, Bounds(10, y, 200, 40)),
      codec,
      codec.decode(doc(text), 1),
    );
    return base.insertNode(b);
  }

  void addBox(Notebook n, String text) {
    final c = n.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(
      box.id,
      modules.codecs.codecFor('noted.note')!.decode(doc(text), 1),
    );
  }

  String norm(String p) {
    final s = File(p).absolute.path.replaceAll(r'\', '/');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  bool same(String? a, String b) => a != null && norm(a) == norm(b);

  String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;

  // The page file text of P's id with [text] in a box: another version of P (a
  // file Y, or A).
  String versionOf(String pText, String text, {double y = 10}) =>
      writePage(pageWith(NotedPage.create(readPage(pText).meta), text, y: y));

  bool dupListed(Notebook nb, String path) => nb.unreadable.any(
    (u) => same(u.path, path) && u.reason.startsWith('duplicate page id'),
  );

  String? reasonOf(Notebook nb, String path) {
    for (final u in nb.unreadable) {
      if (same(u.path, path)) return u.reason;
    }
    return null;
  }

  // Set-up (i) (chosen: B is `chosen.canvas`, A is `<id>.canvas`) or (ii) (B is
  // `<id>.canvas`, A is [aName]), with another page open. A holds MARK_A.
  Future<_W> world({
    required bool chosen,
    String aName = 'dupA.canvas',
    bool withA = true,
    bool recovery = true,
    bool aSame = false,
    Duration? leaveLimit,
  }) async {
    final store = _Store(Directory(dir.path));
    final nb = launch(store, recovery: recovery, leaveLimit: leaveLimit);
    await nb.load();
    final p = nb.currentId!;
    addBox(nb, markP);
    await nb.flush();
    final canonical = '${dir.path}$sep$p.canvas';
    final pText = File(canonical).readAsStringSync();
    final String a, b;
    if (chosen) {
      b = '${dir.path}${sep}chosen.canvas';
      await userMove(File(canonical), b);
      await nb.checkFile(canonical);
      await nb.checkFile(b);
      await nb.adoptUnlistedPageFile(b, p);
      a = canonical;
    } else {
      b = canonical;
      a = '${dir.path}$sep$aName';
    }
    final aText = aSame ? pText : versionOf(pText, markA, y: 100);
    if (withA) {
      File(a).writeAsStringSync(aText);
      await nb.checkFile(a);
    }
    expect(nb.tree[p], isNotNull, reason: 'P is listed from B');
    if (withA) {
      expect(dupListed(nb, a), isTrue, reason: 'A is a listed duplicate');
    }
    await nb.createPage(); // another page stays open
    await nb.flush();
    expect(nb.currentId, isNot(p));
    return _W(nb, p, a, b, aText, store);
  }

  // Undo's outcome: the message of a notice it throws, or null.
  Future<String?> undoSaid(Notebook nb, DeletedPages d) async {
    try {
      await nb.undoDelete(d);
    } on NotebookException catch (e) {
      return e.message;
    }
    return null;
  }

  // A is as it was written, and is still a duplicate, not P.
  void expectAUntouched(_W w) {
    expect(
      File(w.a).readAsStringSync(),
      w.aText,
      reason: 'A is byte-identical',
    );
  }

  group('1-2: registration during the hold', () {
    test('1. a watcher-delivered change to A, then checkFile(A): P stays deleted and A is a duplicate (set-up i, after a folder check)', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      expect(w.nb.isPendingDelete(d), isTrue);
      await w.nb.checkFolders(); // the choice protects P only until a scan sees B missing
      final changed = versionOf(w.aText, markA2, y: 200);
      File(w.a).writeAsStringSync(changed);
      await w.nb.filesChanged([w.a]);
      await w.nb.checkFile(w.a);
      expect(w.nb.tree[w.p], isNull, reason: 'P stays deleted');
      expect(dupListed(w.nb, w.a), isTrue);
      expect(File(w.a).readAsStringSync(), changed, reason: 'A is not written');
      expect(w.nb.deleteHoldsForTest(w.p), isTrue);
    });

    test('2. the same, then two folder checks: no promotion', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      await w.nb.checkFolders();
      final changed = versionOf(w.aText, markA2, y: 200);
      File(w.a).writeAsStringSync(changed);
      await w.nb.filesChanged([w.a]);
      await w.nb.checkFile(w.a);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull, reason: 'A is not promoted');
      expect(
        same(w.nb.chosenFileForTest(w.p).path, w.b),
        isTrue,
        reason: 'the choice stands',
      );
      expect(dupListed(w.nb, w.a), isTrue);
      expect(File(w.a).readAsStringSync(), changed);
      expect(w.nb.isPendingDelete(d), isTrue);
    });
  });

  // The id of P goes to a file in another location: a joined folder, or a binder.
  Future<Directory> otherFolder(String name) =>
      Directory('${root.path}$sep$name').create();

  group('3-6: other registration routes', () {
    test('3. set-up (ii): A in another folder, and in a binder: the folder is joined, goes away, comes back, the binder is opened: A is not registered; Undo restores P at B', () async {
      final w = await world(chosen: false);
      final xdir = await otherFolder('x');
      final xa = '${xdir.path}${sep}other.canvas';
      File(xa).writeAsStringSync(w.aText);
      final bdir = await otherFolder('binder');
      final ba = '${bdir.path}${sep}other.canvas';
      File(ba).writeAsStringSync(w.aText);
      final d = await w.nb.delete(w.p);
      await w.nb.addStandaloneFolder(xdir.path); // _openFolder
      expect(w.nb.tree[w.p], isNull, reason: 'A in a joined folder is not P');
      expect(w.nb.deleteHoldsForTest(w.p), isTrue);
      final away = '${xdir.path}_away';
      await userMove(xdir, away);
      await w.nb.checkFolders();
      await userMove(Directory(away), xdir.path);
      await w.nb.checkFolders(); // _folderBack -> _openFolder
      await w.nb.checkFolders();
      expect(
        w.nb.tree[w.p],
        isNull,
        reason: 'A is not P after the folder is back',
      );
      final s = await w.nb.addBinder(bdir.path); // the binder listing
      expect(s.path, isNotEmpty);
      expect(w.nb.tree[w.p], isNull, reason: 'A in a binder is not P');
      expect(File(xa).readAsStringSync(), w.aText);
      expect(File(ba).readAsStringSync(), w.aText);
      await w.nb.undoDelete(d);
      expect(w.nb.tree[w.p], isNotNull);
      expect(
        same(w.nb.pageFileForTest(w.p), w.b),
        isTrue,
        reason: 'P is back at B',
      );
      expect(File(w.b).existsSync(), isTrue);
      expect(File(xa).readAsStringSync(), w.aText);
      expect(File(ba).readAsStringSync(), w.aText);
    });

    test('4. set-up (i), no rescan: a file Y is put at B before the publish; Undo makes B\'s copy and merges it into B; A stays byte-identical, also after a rescan', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      expect(
        same(w.store.pathFor(w.p), w.a),
        isTrue,
        reason: 'the delete dropped the store path: <id>.canvas is A',
      );
      final y = versionOf(w.aText, markY, y: 300);
      hook = (point, path) async {
        if (point != 'new-before-publish') return;
        hook = null;
        File(w.b).writeAsStringSync(y);
      };
      final said = await undoSaid(w.nb, d);
      expect(said, contains('merged into it'));
      hook = null;
      await w.nb.checkFolders();
      expectAUntouched(w);
      final undoCopies = dir
          .listSync()
          .where((e) => nameOf(e.path).contains('-undo-'))
          .toList();
      expect(
        undoCopies,
        isEmpty,
        reason: 'the copy was merged into B and removed',
      );
      final merged = File(w.b).readAsStringSync();
      expect(merged, contains(markP));
      expect(merged, contains(markY));
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      await w.nb.scanLocationForTest('');
      expectAUntouched(w);
      expect(
        same(w.nb.pageFileForTest(w.p), w.b),
        isTrue,
        reason: 'the pin holds after a rescan',
      );
      expect(dupListed(w.nb, w.a), isTrue);
    });

    test('5. set-up (ii), a rescan during the hold, no file at B: Undo puts P at B; A is byte-identical and there is no copy beside A', () async {
      final w = await world(chosen: false);
      final d = await w.nb.delete(w.p);
      await w.nb.scanLocationForTest('');
      await w.nb.undoDelete(d);
      expectAUntouched(w);
      expect(File(w.b).existsSync(), isTrue);
      expect(File(w.b).readAsStringSync(), contains(markP));
      expect(
        dir.listSync().where((e) => nameOf(e.path).contains('-undo-')),
        isEmpty,
      );
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
    });

    test('6. set-up (i), a held delete (a failed Undo): the folder goes away and comes back, two folder checks: B is not released and A is not promoted; after a let-go A becomes P (guard)', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      w.store.failNew.add(w.p);
      await expectLater(
        w.nb.undoDelete(d),
        throwsA(isA<PagesNotRestoredException>()),
      );
      expect(w.nb.isHeldDelete(d), isTrue);
      final away = '${dir.path}_away';
      await userMove(dir, away);
      await w.nb.checkFolders();
      await userMove(Directory(away), dir.path);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull, reason: 'A is not promoted');
      expect(w.nb.deleteHoldsForTest(w.p), isTrue);
      expect(
        same(w.nb.chosenFileForTest(w.p).path, w.b),
        isTrue,
        reason: 'B is not released',
      );
      expectAUntouched(w);
      // Guard: after a let-go A becomes P at the confirming check.
      w.nb.discardDeleted(d);
      for (var i = 0; i < 4 && w.nb.tree[w.p] == null; i++) {
        await w.nb.checkFolders();
      }
      expect(w.nb.tree[w.p], isNotNull, reason: 'after the let-go A becomes P');
      expect(same(w.nb.pageFileForTest(w.p), w.a), isTrue);
    });
  });

  group('7: the publication path', () {
    for (final equal in [true, false]) {
      test(
        '7. set-up (ii), A lists first: Y put at B before the publish (${equal ? 'equal to A' : 'other bytes'}); the copy is named after B and merged into B; A is byte-identical, P stays at B',
        () async {
          listOrderForTest = 'sort';
          await IOOverrides.runWithIOOverrides(() async {
            final w = await world(chosen: false, aName: '!first.canvas');
            final d = await w.nb.delete(w.p);
            await w.nb.scanLocationForTest('');
            expect(
              same(w.store.pathFor(w.p), w.a),
              isTrue,
              reason: 'a rescan during the hold lists A first',
            );
            final y = equal ? w.aText : versionOf(w.aText, markY, y: 300);
            hook = (point, path) async {
              if (point != 'new-before-publish') return;
              hook = null;
              File(w.b).writeAsStringSync(y);
            };
            final said = await undoSaid(w.nb, d);
            hook = null;
            expect(said, contains('merged into it'));
            await w.nb.checkFolders();
            await w.nb.checkFolders();
            expectAUntouched(w);
            expect(
              same(w.nb.pageFileForTest(w.p), w.b),
              isTrue,
              reason: 'P is registered at B',
            );
            await w.nb.scanLocationForTest('');
            expect(
              same(w.nb.pageFileForTest(w.p), w.b),
              isTrue,
              reason: 'the pin: B after another rescan',
            );
            expect(dupListed(w.nb, w.a), isTrue, reason: 'A is not promoted');
            expect(
              dir.listSync().where((e) => nameOf(e.path).contains('-undo-')),
              isEmpty,
              reason: 'the copy is merged and removed',
            );
            final merged = File(w.b).readAsStringSync();
            expect(merged, contains(markP));
            expect(merged, contains(equal ? markA : markY));
            final fresh = await reload(w.nb);
            expect(
              fresh.tree[w.p],
              isNotNull,
              reason: 'P is listed after a real reload',
            );
            // A fresh notebook ranks B (`<id>.canvas`) before A whatever the
            // listing order: B is P, A is a listed duplicate, and neither file
            // changed (design-review-3 R-2).
            expect(
              same(fresh.pageFileForTest(w.p), w.b),
              isTrue,
              reason: 'B is P after a real reload',
            );
            expect(dupListed(fresh, w.a), isTrue, reason: 'A is a listed duplicate');
            expectAUntouched(w);
            expect(
              File(w.b).readAsStringSync(),
              merged,
              reason: 'the merged versions are in B after a reload',
            );
          }, TracingIoOverrides());
        },
      );
    }
  });

  Uint8List bytesOf(int n) =>
      Uint8List.fromList(List.generate(30, (i) => n * 7 + i));
  String hashName(int n) => attachmentFileName(contentHash(bytesOf(n)), 'bin');

  void giveAssets(String id, Directory at, {int files = 1}) {
    final d = Directory('${at.path}$sep${assetsFolderName(id)}')
      ..createSync(recursive: true);
    for (var i = 1; i <= files; i++) {
      File('${d.path}$sep${hashName(i)}').writeAsBytesSync(bytesOf(i));
    }
  }

  File asset(String id, Directory at, [int n = 1]) =>
      File('${at.path}$sep${assetsFolderName(id)}$sep${hashName(n)}');

  Future<void> until(
    bool Function() ok, {
    int ms = 5000,
    String what = 'the condition',
  }) async {
    final end = DateTime.now().add(Duration(milliseconds: ms) * realIoScale);
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  group('8-10: let go, a failed Undo, the seams', () {
    test('8. guard: discardDeleted lets go: A becomes P after the confirming check (set-up i)', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull);
      w.nb.discardDeleted(d);
      for (var i = 0; i < 4 && w.nb.tree[w.p] == null; i++) {
        await w.nb.checkFolders();
      }
      expect(w.nb.tree[w.p], isNotNull);
      expect(same(w.nb.pageFileForTest(w.p), w.a), isTrue);
    });

    test(
      '8. guard: discardDeleted lets go: A becomes P at once (set-up ii)',
      () async {
        final w = await world(chosen: false);
        final d = await w.nb.delete(w.p);
        expect(w.nb.tree[w.p], isNull);
        w.nb.discardDeleted(d);
        await until(() => w.nb.tree[w.p] != null, what: 'A listed as P');
        expect(same(w.nb.pageFileForTest(w.p), w.a), isTrue);
        expectAUntouched(w);
      },
    );

    test('9. failNew: P is held; A changes and is not promoted; closing the bar lets go, then A becomes P', () async {
      final w = await world(chosen: false);
      final d = await w.nb.delete(w.p);
      w.store.failNew.add(w.p);
      await expectLater(
        w.nb.undoDelete(d),
        throwsA(isA<PagesNotRestoredException>()),
      );
      expect(w.nb.isHeldDelete(d), isTrue);
      final changed = versionOf(w.aText, markA2, y: 200);
      File(w.a).writeAsStringSync(changed);
      await w.nb.filesChanged([w.a]);
      await w.nb.checkFile(w.a);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(
        w.nb.tree[w.p],
        isNull,
        reason: 'A is not promoted while P is held',
      );
      expect(File(w.a).readAsStringSync(), changed);
      w.nb.discardDeleted(d); // closing the bar
      await until(
        () => w.nb.tree[w.p] != null,
        what: 'A listed as P after the let-go',
      );
      expect(same(w.nb.pageFileForTest(w.p), w.a), isTrue);
    });

    test('10. guard: a hold that starts inside confirm-gone-read or promote-duplicate-read gives no release and no adopt', () async {
      final w = await world(chosen: true);
      await userDelete(File(w.b)); // another device deleted the chosen file
      await w.nb.checkFile(w.b);
      var confirmRead = false;
      hook = (point, path) async {
        if (point == 'confirm-gone-read') {
          confirmRead = true;
          w.nb.holdDeleteForTest(w.p);
        }
      };
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      hook = null;
      expect(confirmRead, isTrue, reason: 'the confirm-gone-read hook fired');
      expect(
        same(w.nb.chosenFileForTest(w.p).path, w.b),
        isTrue,
        reason: 'no release under a hold',
      );
      expect(w.nb.tree[w.p], isNull);
      expect(dupListed(w.nb, w.a), isTrue);
      w.nb.holdDeleteForTest(w.p, hold: false);
      // The promotion's own read: the hold starts after A is read.
      var promoteRead = false;
      hook = (point, path) async {
        if (point == 'promote-duplicate-read') {
          promoteRead = true;
          hook = null;
          w.nb.holdDeleteForTest(w.p);
        }
      };
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      hook = null;
      expect(
        promoteRead,
        isTrue,
        reason: 'the promote-duplicate-read hook fired',
      );
      expect(
        w.nb.chosenFileForTest(w.p).path == null ||
            same(w.nb.chosenFileForTest(w.p).path, w.b),
        isTrue,
      );
      expect(w.nb.tree[w.p], isNull, reason: 'A is not adopted under a hold');
      expectAUntouched(w);
      w.nb.holdDeleteForTest(w.p, hold: false);
    });
  });

  group('11-12: the chosen name and the fallback', () {
    test('11. set-up (i) with attachments, no rescan: Undo restores P at B\'s name with its attachments; A byte-identical; no -undo- copy; again after a rescan and a reload', () async {
      final w = await world(chosen: true);
      giveAssets(w.p, dir, files: 2);
      final d = await w.nb.delete(w.p);
      expect(asset(w.p, dir).existsSync(), isFalse, reason: 'set aside');
      await w.nb.undoDelete(d);
      void check() {
        expectAUntouched(w);
        expect(
          File(w.b).readAsStringSync(),
          contains(markP),
          reason: 'P is back at B\'s name',
        );
        expect(asset(w.p, dir).readAsBytesSync(), bytesOf(1));
        expect(asset(w.p, dir, 2).readAsBytesSync(), bytesOf(2));
        expect(
          dir.listSync().where((e) => nameOf(e.path).contains('-undo-')),
          isEmpty,
        );
      }

      check();
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      await w.nb.scanLocationForTest('');
      check();
      expect(
        same(w.nb.pageFileForTest(w.p), w.b),
        isTrue,
        reason: 'the choice holds after a rescan',
      );
      final fresh = await reload(w.nb);
      expect(
        fresh.tree[w.p],
        isNotNull,
        reason: 'P is listed after a real reload',
      );
      expect(
        dupListed(fresh, w.a) || dupListed(fresh, w.b),
        isTrue,
        reason: 'the other file is a listed duplicate',
      );
      check();
    });

    Future<
      ({
        Notebook nb,
        String a,
        String sub,
        Directory x,
        String b,
        String aPath,
        String aText,
      })
    >
    split({required String aName}) async {
      final store = _Store(Directory(dir.path));
      final nb = launch(store);
      await nb.load();
      final x = await otherFolder('x');
      await nb.addStandaloneFolder(x.path);
      final a = nb.currentId!;
      final sub = await nb.createPage(parentId: a);
      addBox(nb, markP);
      await nb.flush();
      await nb.createPage(); // another page stays open
      await nb.flush();
      final b = '${x.path}${sep}chosen_sub.canvas';
      await userMove(File('${dir.path}$sep$sub.canvas'), b);
      await nb.checkFile('${dir.path}$sep$sub.canvas');
      await nb.checkFile(b);
      expect(nb.tree.childrenOf(a).map((m) => m.id), [sub]);
      await nb.adoptUnlistedPageFile(b, sub);
      giveAssets(sub, x);
      final aPath = '${dir.path}$sep$aName';
      final aText = versionOf(File(b).readAsStringSync(), markA, y: 100);
      File(aPath).writeAsStringSync(aText);
      await nb.checkFile(aPath);
      await nb.scanLocationForTest('');
      expect(
        dupListed(nb, aPath),
        isTrue,
        reason: 'A is a listed duplicate of the subpage',
      );
      return (nb: nb, a: a, sub: sub, x: x, b: b, aPath: aPath, aText: aText);
    }

    test('12. fallback: the subpage\'s folder is removed, then Undo: the subpage is at <id>.canvas in the root\'s folder with its attachments; nothing is in the removed folder; A is byte-identical, also after a reload', () async {
      final s = await split(aName: 'subA.canvas');
      final d = await s.nb.delete(s.a);
      await s.nb.removeStandaloneFolder(s.x.path);
      await s.nb.undoDelete(d);
      void check() {
        final r = File('${dir.path}$sep${s.sub}.canvas');
        expect(
          r.existsSync(),
          isTrue,
          reason: 'at <id>.canvas in the root\'s folder',
        );
        expect(r.readAsStringSync(), contains(markP));
        expect(
          asset(s.sub, dir).readAsBytesSync(),
          bytesOf(1),
          reason: 'its attachments',
        );
        expect(
          File(s.aPath).readAsStringSync(),
          s.aText,
          reason: 'A is byte-identical',
        );
        expect(
          File(s.b).existsSync(),
          isFalse,
          reason: 'nothing is put back in the removed folder',
        );
        expect(asset(s.sub, s.x).existsSync(), isFalse);
      }

      check();
      final fresh = await reload(s.nb);
      expect(
        fresh.tree[s.sub],
        isNotNull,
        reason: 'the subpage is listed after a real reload',
      );
      expect(
        dupListed(fresh, s.aPath) ||
            dupListed(fresh, '${dir.path}$sep${s.sub}.canvas'),
        isTrue,
        reason: 'the other file of the subpage is its listed duplicate',
      );
      check();
    });

    test('12b. A at <id>.canvas in the root\'s folder: the -undo- copy merges into A (known gap) and nothing is lost', () async {
      final s = await split(aName: 'placeholder.canvas');
      await userDelete(File(s.aPath));
      final canonical = '${dir.path}$sep${s.sub}.canvas';
      File(canonical).writeAsStringSync(s.aText);
      await s.nb.checkFile(s.aPath);
      await s.nb.checkFile(canonical);
      final d = await s.nb.delete(s.a);
      await s.nb.removeStandaloneFolder(s.x.path);
      final said = await undoSaid(s.nb, d);
      expect(said, contains('merged into it'));
      await s.nb.checkFolders();
      final merged = File(canonical).readAsStringSync();
      expect(merged, contains(markA));
      expect(
        merged,
        contains(markP),
        reason: 'the restored version is merged in',
      );
      expect(
        dir.listSync().where((e) => nameOf(e.path).contains('-undo-')),
        isEmpty,
      );
    });
  });

  group('13: the conflict-copy route', () {
    // A and a sync client's copy of it arrive (the copy is checked first).
    Future<(String, String, String, String)> arrive(_W w) async {
      final aPath = '${dir.path}${sep}dupB.canvas';
      final cPath = '${dir.path}${sep}dupB-HOST.canvas';
      final aText = w.aText;
      final cText = versionOf(w.aText, markA2, y: 200);
      File(aPath).writeAsStringSync(aText);
      File(cPath).writeAsStringSync(cText);
      return (aPath, cPath, aText, cText);
    }

    test('13. during the hold A and A-HOST arrive, the copy is checked first: P is not registered, A is byte-identical, the copy is pending duplicate; let go: merged into A, A is P', () async {
      final w = await world(chosen: false, withA: false);
      final d = await w.nb.delete(w.p);
      final (a, c, aText, cText) = await arrive(w);
      await w.nb.checkFile(c);
      expect(w.nb.tree[w.p], isNull, reason: 'P is not registered');
      expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
      expect(
        File(c).readAsStringSync(),
        cText,
        reason: 'the copy is not merged',
      );
      expect(
        reasonOf(w.nb, c),
        'conflict copy of a duplicate file; not merged',
      );
      expect(dupListed(w.nb, a), isTrue);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(File(a).readAsStringSync(), aText);
      expect(File(c).existsSync(), isTrue);
      w.nb.discardDeleted(d);
      await until(() => w.nb.tree[w.p] != null, what: 'A listed as P');
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      await w.nb.flush();
      expect(same(w.nb.pageFileForTest(w.p), a), isTrue);
      expect(
        File(c).existsSync(),
        isFalse,
        reason: 'the copy is merged into A',
      );
      final merged = File(a).readAsStringSync();
      expect(merged, contains(markA));
      expect(merged, contains(markA2));
    });

    test('13. Undo instead: P is at B, and the copy is listed as a copy of a duplicate', () async {
      final w = await world(chosen: false, withA: false);
      final d = await w.nb.delete(w.p);
      final (a, c, aText, cText) = await arrive(w);
      await w.nb.checkFile(c);
      await w.nb.undoDelete(d);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      expect(File(a).readAsStringSync(), aText);
      expect(File(c).readAsStringSync(), cText);
      expect(
        reasonOf(w.nb, c),
        'conflict copy of a duplicate file; not merged',
      );
      expect(dupListed(w.nb, a), isTrue);
    });

    // The delete of P runs to completion inside [point]: no write to A, no registration.
    for (final point in [
      'conflict-copy-closed',
      'original-read',
      'apply-closed',
    ]) {
      test(
        '13. no hold yet, the delete of P runs to completion inside $point: no write to A and no registration',
        () async {
          final w = await world(chosen: false, withA: false);
          final (a, c, aText, cText) = await arrive(w);
          var fired = false;
          Future<void>? deleting;
          hook = (p, path) async {
            if (p != point || fired) return;
            fired = true;
            hook = null;
            deleting = w.nb.delete(w.p);
            await deleting;
          };
          // apply-closed is reached by A's own check; the others by the copy's.
          await w.nb.checkFile(point == 'apply-closed' ? a : c);
          hook = null;
          expect(fired, isTrue, reason: '$point fired');
          await deleting;
          expect(
            w.nb.tree[w.p],
            isNull,
            reason: 'P is deleted and A is not registered as P',
          );
          expect(
            File(a).readAsStringSync(),
            aText,
            reason: 'A is byte-identical',
          );
          expect(w.nb.deleteHoldsForTest(w.p), isTrue);
          if (point != 'apply-closed') {
            expect(File(c).readAsStringSync(), cText, reason: 'the copy stays');
          }
        },
      );
    }
  });

  group('14: a delete that fails part way', () {
    Future<(_W, String)> withChild({
      bool recovery = true,
      bool aFirst = false,
    }) async {
      final w = await world(
        chosen: false,
        aName: aFirst ? '!first.canvas' : 'dupA.canvas',
        recovery: recovery,
      );
      final child = await w.nb.createPage(parentId: w.p);
      await w.nb.createPage(); // the page that stays open
      await w.nb.flush();
      w.store.failDelete.add(child);
      return (w, child);
    }

    test('14. during the rollback\'s recovery write A changes and is checked: A is not registered; the rollback restores at B and one file lists P', () async {
      final (w, _) = await withChild();
      var fired = false;
      String? registered = 'unset';
      final changed = versionOf(w.aText, markA2, y: 200);
      hook = (point, path) async {
        if (point != 'delete-rollback-keep' || fired) return;
        fired = true;
        File(w.a).writeAsStringSync(changed);
        await w.nb.checkFile(w.a);
        registered = w.nb.registeredPathForTest(w.p);
      };
      Object? error;
      try {
        await w.nb.delete(w.p);
      } on Object catch (e) {
        error = e;
      }
      hook = null;
      expect(error, isNotNull);
      expect(fired, isTrue, reason: 'delete-rollback-keep fired');
      expect(
        registered,
        isNull,
        reason: 'A is not registered as P while the delete is in flight',
      );
      await w.nb.checkFolders();
      expect(
        same(w.nb.pageFileForTest(w.p), w.b),
        isTrue,
        reason: 'the rollback restored P at B',
      );
      expect(File(w.b).readAsStringSync(), contains(markP));
      expect(File(w.a).readAsStringSync(), changed, reason: 'A is not written');
      expect(dupListed(w.nb, w.a), isTrue);
    });

    // The rollback's read of B, slow enough to let the folder's lock go, answers
    // with P's version, but B holds another file by then.
    for (final (what, there) in [('the restored page', false), ('a file that holds it already', true)]) {
      test('14. the rollback reads $what slowly, and it changes meanwhile: the deleted version is still kept', () async {
        final (w, _) = await withChild();
        final pText = File(w.b).readAsStringSync();
        final other = versionOf(pText, markY, y: 300);
        final reads = HeldReads.install();
        HeldRead? read;
        hook = (point, path) async {
          if (point != 'delete-rollback-keep') return;
          if (there) File(w.b).writeAsStringSync(pText);
          read = reads.hold(w.b);
        };
        final deleted = w.nb.delete(w.p).then<Object?>((_) => null, onError: (Object e) => e);
        await realIoUntil(() => read?.asked ?? false, 'the rollback to read B');
        await w.nb.folderLocks.run(dir, () async => File(w.b).writeAsStringSync(other)).timeout(const Duration(seconds: 5));
        read!.end();
        expect(await deleted, isNotNull);
        final inFolder = [for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()];
        final inRecovery = [for (final e in (await w.nb.recoveryStoreForTest!.list()).entries) e.pageText];
        // Beside the file that isn't it, or, where it was put back, in recovery.
        expect((there ? inFolder : [...inFolder, ...inRecovery]).where((t) => t.contains(markP)), isNotEmpty);
        expect(inFolder.where((t) => t.contains(markY)), isNotEmpty);
      });
    }

    test('14. a slow read of a deleted page: a file the store takes for the page meanwhile is still its choice after it', () async {
      final (w, child) = await withChild();
      w.store.failDelete.clear();
      final childFile = '${dir.path}$sep$child.canvas', found = '${dir.path}${sep}found.canvas';
      final reads = HeldReads.install();
      final first = reads.hold(w.b), second = reads.hold(childFile);
      String? choice;
      hook = (point, path) async {
        if (point == 'delete-before-unlink') choice ??= w.store.adoptionOf(child);
      };
      final deleted = w.nb.delete(w.p);
      await realIoUntil(() => first.asked, 'the read of the page');
      w.store.unadopt(child); // as a scan does; the read maps it for itself
      first.end();
      await realIoUntil(() => second.asked, 'the read of its subpage');
      await w.nb.folderLocks.run(dir, () async => w.store.adopt(child, found)).timeout(const Duration(seconds: 5));
      second.end();
      await deleted;
      expect(choice, found);
    });

    test('14. a change between the first unlink and the rollback: A is not registered; P is back at B', () async {
      final (w, _) = await withChild();
      var calls = 0;
      var fired = false;
      String? registered = 'unset';
      final changed = versionOf(w.aText, markA2, y: 200);
      hook = (point, path) async {
        if (point != 'delete-before-unlink') return;
        if (++calls != 2) return; // the child's unlink, after P's
        fired = true;
        File(w.a).writeAsStringSync(changed);
        await w.nb.checkFile(w.a);
        registered = w.nb.registeredPathForTest(w.p);
      };
      try {
        await w.nb.delete(w.p);
      } on Object {
        // The delete fails and is rolled back.
      }
      hook = null;
      expect(fired, isTrue);
      expect(
        registered,
        isNull,
        reason: 'A is not registered between the unlink and the rollback',
      );
      await w.nb.checkFolders();
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      expect(File(w.a).readAsStringSync(), changed);
      expect(dupListed(w.nb, w.a), isTrue);
    });

    test('14. held variant: recovery is unavailable during the rollback, Y is put at B before the restore and the copy is refused: the rollback ends held; a rescan (A first); Undo: the copy is named after B and merged into B; A is byte-identical', () async {
      listOrderForTest = 'sort';
      await IOOverrides.runWithIOOverrides(() async {
        final (w, _) = await withChild(aFirst: true);
        final y = versionOf(w.aText, markY, y: 300);
        var putY = false;
        hook = (point, path) async {
          if (point == 'new-before-publish' && !putY) {
            putY = true;
            File(w.b).writeAsStringSync(y);
          }
          if (point == 'undo-copy-before-publish') {
            throw const FileSystemException('copy refused');
          }
          if (point == 'delete-rollback-keep') {
            throw const FileSystemException('recovery is unavailable');
          }
        };
        Object? error;
        try {
          await w.nb.delete(w.p);
        } on Object catch (e) {
          error = e;
        }
        expect(putY, isTrue);
        expect(
          error,
          isA<PagesNotRestoredException>(),
          reason: 'the rollback ends held',
        );
        final held = (error! as PagesNotRestoredException).deleted;
        expect(w.nb.isHeldDelete(held), isTrue);
        await w.nb.scanLocationForTest('');
        // Y at B is B coming back from outside: listed as P (0053); A is not.
        expect(
          same(w.nb.registeredPathForTest(w.p), w.b),
          isTrue,
          reason: 'P is registered at B, not at A',
        );
        expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
        expectAUntouched(w);
        hook = null;
        final said = await undoSaid(w.nb, held);
        expect(said, contains('merged into it'));
        await w.nb.checkFolders();
        expectAUntouched(w);
        expect(
          dir.listSync().where((e) => nameOf(e.path).contains('-undo-')),
          isEmpty,
          reason: 'the copy is merged into B and removed',
        );
        final merged = File(w.b).readAsStringSync();
        expect(merged, contains(markP));
        expect(merged, contains(markY));
        expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      }, TracingIoOverrides());
    });

    test('4. quit variant: a held page of a chosen file is copied at quit, named after B, never beside A', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      w.store.failNew.add(w.p);
      await expectLater(
        w.nb.undoDelete(d),
        throwsA(isA<PagesNotRestoredException>()),
      );
      w.store.failNew.clear();
      expect(await w.nb.prepareToExit(), isTrue);
      final copies = dir
          .listSync()
          .where((e) => nameOf(e.path).contains('-undo-'))
          .map((e) => nameOf(e.path))
          .toList();
      expect(copies, hasLength(1));
      expect(
        copies.single,
        startsWith('chosen-undo-'),
        reason: 'named after B',
      );
      expectAUntouched(w);
    });
  });

  group('15-17: header writes, queue moves, recovery replay', () {
    test('15. set-up (ii), after a rescan, during the hold: adopt(A) and rename(P) are refused; A is byte-identical', () async {
      final w = await world(chosen: false);
      final d = await w.nb.delete(w.p);
      await w.nb.scanLocationForTest('');
      Object? adoptError;
      try {
        await w.nb.adoptUnlistedPageFile(w.a, w.p);
      } on Object catch (e) {
        adoptError = e;
      }
      expect(adoptError, isA<NotebookException>());
      expect(
        (adoptError! as NotebookException).message,
        contains('just deleted'),
      );
      Object? renameError;
      try {
        await w.nb.rename(w.p, 'New title');
      } on Object catch (e) {
        renameError = e;
      }
      expect(
        renameError,
        isA<NotebookException>(),
        reason: 'rename of a held page is refused (without the change it wrote A\'s header)',
      );
      expectAUntouched(w);
      expect(w.nb.tree[w.p], isNull);
      await w.nb.undoDelete(d);
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      expectAUntouched(w);
    });

    test('16. guard: a deferred copy, the folder goes away and comes back: the hold stays, and the drain promotes the file once the delete is let go', () async {
      final w = await world(chosen: false, withA: false);
      final d = await w.nb.delete(w.p);
      final aPath = '${dir.path}${sep}dupB.canvas';
      final cPath = '${dir.path}${sep}dupB-HOST.canvas';
      File(aPath).writeAsStringSync(w.aText);
      File(cPath).writeAsStringSync(versionOf(w.aText, markA2, y: 200));
      await w.nb.checkFile(cPath);
      expect(
        reasonOf(w.nb, cPath),
        'conflict copy of a duplicate file; not merged',
        reason: 'the copy is deferred first',
      );
      final away = '${dir.path}_away';
      await userMove(dir, away);
      await w.nb.checkFolders();
      await userMove(Directory(away), dir.path);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      await w.nb.checkFile(aPath);
      await w.nb.checkFile(cPath);
      expect(
        w.nb.deleteHoldsForTest(w.p),
        isTrue,
        reason: 'Undo is still offered',
      );
      expect(w.nb.tree[w.p], isNull);
      w.nb.discardDeleted(d);
      for (var i = 0; i < 4 && w.nb.tree[w.p] == null; i++) {
        await w.nb.checkFolders();
      }
      expect(w.nb.deleteHoldsForTest(w.p), isFalse);
      expect(w.nb.tree[w.p], isNotNull, reason: 'the drain promoted the file');
    });

    test('17. recovery replay: an entry of P is written during the hold; a replay pass leaves it and A; after Undo it replays into B', () async {
      final w = await world(chosen: false);
      final pText = File(w.b).readAsStringSync();
      final d = await w.nb.delete(w.p);
      await w.nb.scanLocationForTest('');
      final mine = readPage(versionOf(pText, markY, y: 300));
      await RecoveryStore(rec).write(
        folder: dir.path,
        page: mine,
        baseText: pText,
        time: DateTime.now(),
      );
      await w.nb.recoverNowForTest();
      expectAUntouched(w);
      expect(
        (await RecoveryStore(rec).list()).entries,
        hasLength(1),
        reason: 'the entry stays',
      );
      await w.nb.undoDelete(d);
      await w.nb.recoverNowForTest();
      await w.nb.checkFolders();
      expectAUntouched(w);
      expect(
        File(w.b).readAsStringSync(),
        contains(markY),
        reason: 'the entry replayed into B',
      );
      expect((await RecoveryStore(rec).list()).entries, isEmpty);
    });
  });

  group('18: parked fix 1, the delete is bound to B', () {
    for (final chosen in [false, true]) {
      test(
        '18. A has B\'s bytes; B disappears and a rescan selects A between the delete\'s read and its unlink (set-up ${chosen ? 'i: a guard, the hold adopts B, which keeps the rescan off A' : 'ii'}): A exists and is byte-identical, also after a real reload',
        () async {
          listOrderForTest = 'sort';
          await IOOverrides.runWithIOOverrides(() async {
            final w = await world(
              chosen: chosen,
              aName: '!first.canvas',
              aSame: true,
            );
            var fired = false;
            var selected = false;
            hook = (point, path) async {
              if (point != 'delete-before-unlink' || fired) return;
              fired = true;
              if (File(w.b).existsSync()) File(w.b).deleteSync();
              await w.nb.scanLocationForTest('');
              selected = same(w.store.pathFor(w.p), w.a);
            };
            DeletedPages? gone;
            try {
              gone = await w.nb.delete(w.p);
            } on Object {
              // The delete may stop; A must be untouched either way.
            }
            hook = null;
            expect(fired, isTrue, reason: 'delete-before-unlink fired');
            // Set-up (i): the hold's adoption of B keeps a rescan from selecting A at all.
            if (!chosen) {
              expect(
                selected,
                isTrue,
                reason: 'the rescan selected A as the page file',
              );
            }
            expect(
              File(w.a).existsSync(),
              isTrue,
              reason: 'A is not deleted in place of B',
            );
            expectAUntouched(w);
            await w.nb.checkFolders();
            expectAUntouched(w);
            if (gone != null) {
              await w.nb.undoDelete(gone);
              await w.nb.checkFolders();
              expect(
                File(w.b).existsSync(),
                isTrue,
                reason: 'Undo put P back at B',
              );
              expectAUntouched(w);
              // P is at B and A, holding the same id, is its listed duplicate.
              expect(
                same(w.nb.pageFileForTest(w.p), w.b),
                isTrue,
                reason: 'P is registered at B after Undo',
              );
              expect(
                dupListed(w.nb, w.a),
                isTrue,
                reason: 'A is a listed duplicate after Undo',
              );
            }
            final fresh = await reload(w.nb);
            expectAUntouched(w);
            expect(
              fresh.tree[w.p],
              isNotNull,
              reason: 'after a reload A is the page: nothing is lost',
            );
          }, TracingIoOverrides());
        },
      );
    }
  });

  group('19: Codex R-1, the expiry waits for the duplicate\'s promotion', () {
    test('19. chosen B deleted, P arrives in a joined folder, the bar is dismissed at once: the duplicate is promoted and the attachments are not lost', () async {
      final w = await world(chosen: true, withA: false);
      giveAssets(w.p, dir, files: 2);
      final x = await otherFolder('x');
      await w.nb.addStandaloneFolder(x.path);
      final d = await w.nb.delete(w.p);
      final xa = '${x.path}${sep}fromsync.canvas';
      File(xa).writeAsStringSync(w.aText);
      await w.nb.checkFile(xa);
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull, reason: 'held as a duplicate');
      expect(dupListed(w.nb, xa), isTrue);
      w.nb.discardDeleted(d); // dismissed before another folder check
      await Future<void>.delayed(
        const Duration(milliseconds: 600),
      ); // the expiry runs
      bool anywhere() => root
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => nameOf(f.path) == hashName(1));
      expect(
        anywhere(),
        isTrue,
        reason: 'an attachment copy survives the expiry',
      );
      for (var i = 0; i < 6; i++) {
        await w.nb.checkFolders();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(w.nb.tree[w.p], isNotNull, reason: 'the duplicate is promoted');
      await until(
        () => asset(w.p, x).existsSync() || asset(w.p, dir).existsSync(),
        what: 'the attachments back beside the promoted page',
      );
      expect(
        asset(w.p, x).existsSync()
            ? asset(w.p, x).readAsBytesSync()
            : asset(w.p, dir).readAsBytesSync(),
        bytesOf(1),
      );
    });

    // A folder check confirms B and is inside the promotion when the expiry of the
    // dismissed delete runs: the attachments are kept (the expiry's own check).
    test('19b. a folder check is mid-promotion when the expiry runs: the attachments are kept and the page comes back with them', () async {
      final w = await world(chosen: true, withA: false);
      giveAssets(w.p, dir, files: 2);
      final x = await otherFolder('x');
      await w.nb.addStandaloneFolder(x.path);
      final d = await w.nb.delete(w.p);
      final xa = '${x.path}${sep}fromsync.canvas';
      File(xa).writeAsStringSync(w.aText);
      await w.nb.checkFile(xa);
      await w.nb.checkFolders();
      final gate = Completer<void>();
      final reached = Completer<void>();
      hook = (point, path) async {
        if (point != 'promote-duplicate-read' || reached.isCompleted) return;
        reached.complete();
        await gate.future;
      };
      w.nb.discardDeleted(d);
      final check = w.nb
          .checkFolders(); // confirms B and stops inside the promotion
      for (var i = 0; i < 8 && !reached.isCompleted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(
        reached.isCompleted,
        isTrue,
        reason: 'promote-duplicate-read fired',
      );
      await Future<void>.delayed(
        const Duration(milliseconds: 600),
      ); // the expiry runs now
      bool anywhere() => root
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => nameOf(f.path) == hashName(1));
      expect(
        anywhere(),
        isTrue,
        reason: 'an attachment copy survives the expiry',
      );
      gate.complete();
      await check;
      hook = null;
      for (var i = 0; i < 6; i++) {
        await w.nb.checkFolders();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(w.nb.tree[w.p], isNotNull, reason: 'the duplicate is promoted');
      await until(
        () => asset(w.p, x).existsSync() || asset(w.p, dir).existsSync(),
        what: 'the attachments back beside the promoted page',
      );
    });

    // A quit must not wait on a stalled promotion read: it gives up within the limit.
    test('19c. set-up (ii), quit: a stalled promotion read does not block the quit past its limit, and the attachments are kept', () async {
      final w = await world(chosen: false, withA: false);
      giveAssets(w.p, dir, files: 2);
      final x = await otherFolder('x');
      await w.nb.addStandaloneFolder(x.path);
      await w.nb.delete(w.p);
      final xa = '${x.path}${sep}fromsync.canvas';
      File(xa).writeAsStringSync(w.aText);
      await w.nb.checkFile(xa);
      await w.nb.checkFolders();
      final gate = Completer<void>();
      var fired = false;
      hook = (point, path) async {
        if (point != 'promote-duplicate-read' || fired) return;
        fired = true;
        await gate.future;
      };
      Notebook.expiryQuitLimit = const Duration(milliseconds: 500);
      addTearDown(() => Notebook.expiryQuitLimit = const Duration(seconds: 5));
      final started = DateTime.now();
      await w.nb.discardPendingDelete().timeout(const Duration(seconds: 20));
      final took = DateTime.now().difference(started);
      expect(fired, isTrue, reason: 'promote-duplicate-read fired');
      expect(
        took,
        lessThan(const Duration(seconds: 5)),
        reason: 'the quit returned within its limit',
      );
      bool anywhere() => root
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => nameOf(f.path) == hashName(1));
      expect(anywhere(), isTrue, reason: 'the attachments are kept');
      gate.complete();
      hook = null;
    });

    // A promotion whose read fails for several folder checks must not orphan the set-aside.
    test('19e. the duplicate\'s read fails for 4+ folder checks, then succeeds: the page is listed with its attachments', () async {
      final w = await world(chosen: true, withA: false);
      giveAssets(w.p, dir, files: 2);
      final x = await otherFolder('x');
      await w.nb.addStandaloneFolder(x.path);
      final d = await w.nb.delete(w.p);
      final xa = '${x.path}${sep}fromsync.canvas';
      File(xa).writeAsStringSync(w.aText);
      await w.nb.checkFile(xa);
      await w.nb.checkFolders();
      var failing = true;
      var calls = 0;
      hook = (point, path) async {
        if (point != 'promote-duplicate-read' || !failing) {
          return;
        }
        calls++;
        throw const FileSystemException('read fails');
      };
      w.nb.discardDeleted(d);
      for (var i = 0; i < 8; i++) {
        await w.nb.checkFolders();
        await w.nb.checkFile(
          '${dir.path}$sep${w.p}.canvas',
        ); // each look retries the kept set-aside
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(
        calls,
        greaterThanOrEqualTo(1),
        reason: 'the promotion was tried and failed',
      );
      expect(w.nb.tree[w.p], isNull);
      bool anywhere() => root
          .listSync(recursive: true)
          .whereType<File>()
          .any((f) => nameOf(f.path) == hashName(1));
      expect(anywhere(), isTrue, reason: 'the set-aside is still there');
      failing = false;
      await w.nb.checkFile(xa); // the file is seen again
      for (var i = 0; i < 6; i++) {
        await w.nb.checkFolders();
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(w.nb.tree[w.p], isNotNull, reason: 'the page is listed');
      // The watcher's look at the page's name in the deleted page's folder tries the kept set-aside again.
      await w.nb.checkFile('${dir.path}$sep${w.p}.canvas');
      await until(
        () => asset(w.p, x).existsSync() || asset(w.p, dir).existsSync(),
        what: 'the attachments back beside the page',
      );
    });

    test('19d. adoption already running when the page is deleted: A is not registered and the delete stays held', () async {
      final w = await world(chosen: false, withA: true);
      final gate = Completer<void>();
      final reached = Completer<void>();
      hook = (point, path) async {
        if (point != 'adopt-closed' || reached.isCompleted) return;
        reached.complete();
        await gate.future;
      };
      final adopt = w.nb.adoptUnlistedPageFile(w.a, w.p);
      Object? error;
      final done = adopt.then<void>((_) {}, onError: (Object e) => error = e);
      await reached.future.timeout(const Duration(seconds: 5));
      final d = await w.nb.delete(w.p);
      gate.complete();
      await done;
      hook = null;
      expect(
        error,
        isA<NotebookException>(),
        reason: 'the adoption is refused as the guard does',
      );
      expect(w.nb.tree[w.p], isNull, reason: 'A is not registered as P');
      expect(
        w.nb.deleteHoldsForTest(w.p),
        isTrue,
        reason: 'the delete stays held',
      );
      expectAUntouched(w);
      await w.nb.undoDelete(d);
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
    });
  });

  group('20: parked fix 3, a detached close save', () {
    test('20. the close save detaches, A has B\'s bytes, the save resolves after the unlink and a rescan to A: A is untouched', () async {
      listOrderForTest = 'sort';
      await IOOverrides.runWithIOOverrides(() async {
        final w = await world(
          chosen: false,
          aName: '!first.canvas',
          aSame: true,
          leaveLimit: const Duration(milliseconds: 200),
        );
        final other = w.nb.currentId!;
        await w.nb.open(w.p);
        w.nb.current!.createBoxAt(
          const Bounds(10, 10, 0, 0),
        ); // an edit not yet saved
        final gate = Completer<void>();
        final reached = Completer<void>();
        var fired = false;
        hook = (point, path) async {
          if (point != 'check-start' || fired) return;
          fired = true;
          reached.complete();
          await gate.future;
        };
        unawaited(w.nb.flush()); // the save, held in its look at the file
        await reached.future.timeout(const Duration(seconds: 5));
        await w.nb
            .open(other)
            .timeout(
              const Duration(seconds: 5),
            ); // the leave times out: the save detaches
        expect(w.nb.currentId, other);
        // A delete can't start while the save is busy (the guard), so the hold is the seam's: B
        // is unlinked as the delete would, and a rescan makes A the store's path of P.
        w.nb.holdDeleteForTest(w.p);
        await userDelete(File(w.b));
        await w.nb.scanLocationForTest('');
        expect(
          same(w.store.pathFor(w.p), w.a),
          isTrue,
          reason: 'the rescan made A the store path of P',
        );
        gate.complete();
        await w.nb.flush();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        hook = null;
        expectAUntouched(w);
        expect(File(w.a).readAsStringSync(), w.aText);
      }, TracingIoOverrides());
    });
  });

  group('21: the open page', () {
    for (final open in [false, true]) {
      test(
        '21. A has B\'s bytes, B disappears and a rescan selects A in the delete (P ${open ? 'open' : 'closed'}); Undo: P at B, A a listed duplicate',
        () async {
          listOrderForTest = null;
          await IOOverrides.runWithIOOverrides(() async {
            final w = await world(
              chosen: false,
              aName: '-first.canvas',
              aSame: true,
            );
            if (open) await w.nb.open(w.p);
            var fired = false;
            hook = (point, path) async {
              if (point != 'delete-before-unlink' || fired) return;
              fired = true;
              File(w.b).deleteSync();
              await w.nb.scanLocationForTest('');
            };
            final d = await w.nb.delete(w.p);
            hook = null;
            expect(fired, isTrue);
            await w.nb.undoDelete(d);
            await w.nb.checkFolders();
            expect(
              same(w.nb.pageFileForTest(w.p), w.b),
              isTrue,
              reason: 'P is at B',
            );
            expect(
              dupListed(w.nb, w.a),
              isTrue,
              reason: 'A is a listed duplicate',
            );
          }, TracingIoOverrides());
        },
      );
    }
  });
}
