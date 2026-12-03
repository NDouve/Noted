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

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart';
import 'support/notebook_folder.dart';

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
  }) async {
    if (failNew.contains(page.id)) throw const FileSystemException('destination gone');
    return super.saveNewText(page, text, beforePublish: beforePublish, onPublishStamp: onPublishStamp, at: at);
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
  }) {
    onDelete?.call(pageId);
    if (failDelete.contains(pageId)) throw const FileSystemException('source gone');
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
      n.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook launch(PageStore st) {
    final nb = Notebook(
      st,
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: rec,
      bindersFile: File('${app.path}${sep}binders.json'),
      folderCheckInterval: Duration.zero,
    );
    nb.syncHook = (point, path) async => hook?.call(point, path);
    made.add(nb);
    return nb;
  }

  void kill(Notebook nb) => nb.dispose();

  NotedPage pageWith(NotedPage base, String text, {double y = 10}) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(createBox(codec, Bounds(10, y, 200, 40)), codec, codec.decode(doc(text), 1));
    return base.insertNode(b);
  }

  void addBox(Notebook n, String text) {
    final c = n.current!;
    final box = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(box.id, modules.codecs.codecFor('noted.note')!.decode(doc(text), 1));
  }

  String norm(String p) {
    final s = File(p).absolute.path.replaceAll(r'\', '/');
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  bool same(String? a, String b) => a != null && norm(a) == norm(b);

  String nameOf(String path) => path.split(RegExp(r'[\\/]')).last;

  // The page file text of P's id with [text] in a box: another version of P (a
  // file Y, or A).
  String versionOf(String pText, String text, {double y = 10}) => writePage(pageWith(NotedPage.create(readPage(pText).meta), text, y: y));

  bool dupListed(Notebook nb, String path) => nb.unreadable.any((u) => same(u.path, path) && u.reason.startsWith('duplicate page id'));

  String? reasonOf(Notebook nb, String path) {
    for (final u in nb.unreadable) {
      if (same(u.path, path)) return u.reason;
    }
    return null;
  }

  Set<String> allIds(Notebook nb) {
    final out = <String>{};
    void walk(List<PageMeta> l) {
      for (final p in l) {
        out.add(p.id);
        walk(nb.tree.childrenOf(p.id));
      }
    }

    walk(nb.tree.roots);
    return out;
  }

  // Set-up (i) (chosen: B is `chosen.canvas`, A is `<id>.canvas`) or (ii) (B is
  // `<id>.canvas`, A is [aName]), with another page open. A holds MARK_A.
  Future<_W> world({required bool chosen, String aName = 'dupA.canvas', Notebook Function(_Store)? build}) async {
    final store = _Store(dir);
    var nb = build != null ? build(store) : launch(store);
    await nb.load();
    final p = nb.currentId!;
    addBox(nb, markP);
    await nb.flush();
    final canonical = '${dir.path}$sep$p.canvas';
    final pText = File(canonical).readAsStringSync();
    final String a, b;
    if (chosen) {
      b = '${dir.path}${sep}chosen.canvas';
      File(canonical).renameSync(b);
      await nb.checkFile(canonical);
      await nb.checkFile(b);
      await nb.adoptUnlistedPageFile(b, p);
      a = canonical;
    } else {
      b = canonical;
      a = '${dir.path}$sep$aName';
    }
    final aText = versionOf(pText, markA, y: 100);
    File(a).writeAsStringSync(aText);
    await nb.checkFile(a);
    expect(nb.tree[p], isNotNull, reason: 'P is listed from B');
    expect(dupListed(nb, a), isTrue, reason: 'A is a listed duplicate');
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
    expect(File(w.a).readAsStringSync(), w.aText, reason: 'A is byte-identical');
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
      expect(same(w.nb.chosenFileForTest(w.p).path, w.b), isTrue, reason: 'the choice stands');
      expect(dupListed(w.nb, w.a), isTrue);
      expect(File(w.a).readAsStringSync(), changed);
      expect(w.nb.isPendingDelete(d), isTrue);
    });
  });

  // The id of P goes to a file in another location: a joined folder, or a binder.
  Future<Directory> otherFolder(String name) => Directory('${root.path}$sep$name').create();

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
      xdir.renameSync(away);
      await w.nb.checkFolders();
      Directory(away).renameSync(xdir.path);
      await w.nb.checkFolders(); // _folderBack -> _openFolder
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull, reason: 'A is not P after the folder is back');
      final s = await w.nb.addBinder(bdir.path); // the binder listing
      expect(s.path, isNotEmpty);
      expect(w.nb.tree[w.p], isNull, reason: 'A in a binder is not P');
      expect(File(xa).readAsStringSync(), w.aText);
      expect(File(ba).readAsStringSync(), w.aText);
      await w.nb.undoDelete(d);
      expect(w.nb.tree[w.p], isNotNull);
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue, reason: 'P is back at B');
      expect(File(w.b).existsSync(), isTrue);
      expect(File(xa).readAsStringSync(), w.aText);
      expect(File(ba).readAsStringSync(), w.aText);
    });

    test('4. set-up (i), no rescan: a file Y is put at B before the publish; Undo makes B\'s copy and merges it into B; A stays byte-identical, also after a rescan', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      expect(same(w.store.pathFor(w.p), w.a), isTrue, reason: 'the delete dropped the store path: <id>.canvas is A');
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
      final undoCopies = dir.listSync().where((e) => nameOf(e.path).contains('-undo-')).toList();
      expect(undoCopies, isEmpty, reason: 'the copy was merged into B and removed');
      final merged = File(w.b).readAsStringSync();
      expect(merged, contains(markP));
      expect(merged, contains(markY));
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
      await w.nb.scanLocationForTest('');
      expectAUntouched(w);
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue, reason: 'the pin holds after a rescan');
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
      expect(dir.listSync().where((e) => nameOf(e.path).contains('-undo-')), isEmpty);
      expect(same(w.nb.pageFileForTest(w.p), w.b), isTrue);
    });

    test('6. set-up (i), a held delete (a failed Undo): the folder goes away and comes back, two folder checks: B is not released and A is not promoted; after a let-go A becomes P (guard)', () async {
      final w = await world(chosen: true);
      final d = await w.nb.delete(w.p);
      w.store.failNew.add(w.p);
      await expectLater(w.nb.undoDelete(d), throwsA(isA<PagesNotRestoredException>()));
      expect(w.nb.isHeldDelete(d), isTrue);
      final away = '${dir.path}_away';
      dir.renameSync(away);
      await w.nb.checkFolders();
      Directory(away).renameSync(dir.path);
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      await w.nb.checkFolders();
      expect(w.nb.tree[w.p], isNull, reason: 'A is not promoted');
      expect(w.nb.deleteHoldsForTest(w.p), isTrue);
      expect(same(w.nb.chosenFileForTest(w.p).path, w.b), isTrue, reason: 'B is not released');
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
}
