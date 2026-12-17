// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// R-2 (review 2026-12-17 run-diff): a draft an inline editor holds (a flow
// cell, registered with `addEditorCommit`) is committed while the open page
// is still writable, before a path that ends write access saves, keeps or
// forgets the page. The draft here is a fake editor commit that adds a box,
// which is what the flow commit does to the page record.
//
// The draft is an item added to an existing flow box through `editBox` with
// an undo step, as a flow cell's commit does.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/icloud_world.dart' as ic;
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';

const _codec = FlowCodec();

bool _hasDraftItem(NotedPage page, String boxId) {
  final node = page.node(boxId);
  if (node is! BoxRecord) return false;
  return _codec.decode(node.data!.decode(), 1).itemsById.containsKey('draft');
}

/// An open editor's draft, as a flow cell holds one: an item added to an
/// existing flow box through `editBox` with an undo step, once, when the
/// editor is asked to commit.
class _Draft {
  _Draft._(this.nb, this.boxId);

  /// Puts a flow box in the open page, saves it where it can be, then opens
  /// the draft on it.
  static Future<_Draft> open(Notebook nb) async {
    final c = nb.current!;
    final box = createBox(_codec, const Bounds(20, 20, 600, 300));
    c.insertBox(box);
    await nb.flush();
    final d = _Draft._(nb, box.id);
    c.addEditorCommit(d._commit);
    return d;
  }

  final Notebook nb;
  final String boxId;
  bool committed = false;

  void _commit() {
    if (committed) return;
    committed = true;
    final c = nb.current!;
    final data = _codec.decode((c.page.node(boxId)! as BoxRecord).data!.decode(), 1);
    final r = applyFlowOps(data, [
      FlowWireOp.addItem({'id': 'draft', 'title': 'Typed', 'start': '2026-12-01', 'end': '2026-12-05'}),
    ]) as FlowOpsApplied;
    c.editBox(boxId, r.data, undo: FlowEdit(r.inverse));
  }

  bool inPage() => _hasDraftItem(nb.current!.page, boxId);
  bool kept(NotedPage page) => _hasDraftItem(page, boxId);
}

List<String> _rows(Notebook nb) => [for (final n in nb.tree.roots) n.id];

void main() {
  final binderOther = Binder.create(title: 'Other', color: binderPalette[2]);

  group('default folder and open file (TroubleWorld)', () {
    late TroubleWorld w;
    setUp(() async {
      w = TroubleWorld();
      await w.init();
    });
    tearDown(() => w.dispose());

    test('the folder becomes unavailable with a draft open: the draft is in the page and kept; no ghost row', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      final d = await _Draft.open(nb);
      final rowsBefore = _rows(nb);
      final away = Directory('${w.root.path}/away');
      w.pages.renameSync(away.path);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue, reason: 'the draft was committed before the page turned read-only');
      final kept = (await nb.pendingRecovery()).entries;
      expect(kept.map((e) => e.pageId), [id]);
      expect(d.kept(kept.single.page), isTrue);
      expect(_rows(nb).toSet().difference(rowsBefore.toSet()), isEmpty, reason: 'no ghost row in the tree');
      away.renameSync(w.pages.path);
    });

    test('the open file is replaced by an unreadable one: the draft is in the _blockKeep entry', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      final d = await _Draft.open(nb);
      w.pageFile(id).writeAsStringSync('{ not json');
      await nb.checkFile(w.pageFile(id).path);
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries;
      expect(kept.single.pageId, id);
      expect(d.kept(kept.single.page), isTrue);
      expect(nb.readOnlyReason, contains('kept in recovery'));
    });

    test('the controller is already read-only during the first await of a folder loss', () async {
      final nb = w.make();
      await nb.load();
      await _Draft.open(nb);
      final seen = <bool>[];
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'write') seen.add(nb.current!.readOnly);
      };
      final away = Directory('${w.root.path}/away');
      w.pages.renameSync(away.path);
      await nb.checkFolders();
      expect(seen, isNotEmpty, reason: 'the flush kept the committed draft');
      expect(seen, everyElement(isTrue), reason: 'read-only from the commit on, not only after the flush');
      away.renameSync(w.pages.path);
    });

    test('the controller is already read-only while a blocked file is being kept', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      await _Draft.open(nb);
      final seen = <bool>[];
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'write') seen.add(nb.current!.readOnly);
      };
      w.pageFile(id).writeAsStringSync('{ not json');
      await nb.checkFile(w.pageFile(id).path);
      expect(seen, isNotEmpty);
      expect(seen, everyElement(isTrue));
    });

    // The order against `s.floor` is not observable here: a probe with the
    // commit after the floor (also with a retry stalled in file I/O) left the
    // same page, file and recovery. Both Discard tests check the outcome only.
    test('Discard succeeds: the draft is discarded and nothing is saved past the floor', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final d = await _Draft.open(nb);
      w.storeFor(w.pages).failWith = null;
      await nb.discardChanges();
      expect(nb.currentId, id);
      expect(d.committed, isTrue, reason: 'committed by Discard');
      expect(nb.current!.page.nodes, isEmpty);
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
      expect(w.recFiles(), isEmpty);
    });

    test('Discard fails: the draft is kept in the page and saved with it', () async {
      final nb = w.make();
      await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final d = await _Draft.open(nb);
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete') throw accessDenied();
      };
      await expectLater(nb.discardChanges(), throwsA(isA<NotebookException>()));
      expect(d.inPage(), isTrue, reason: 'the draft is part of the page again');
      nb.recoveryStoreForTest!.hook = null;
      await nb.flush();
      final held = (await nb.pendingRecovery()).entries.single;
      expect(d.kept(held.page), isTrue);
    });
  });

  group('binders', () {
    late Directory root;
    late Directory folder;
    late Directory away;
    late Notebook nb;
    late String pageId;

    File binderFile() => File('${folder.path}/$binderFileName');

    Notebook makeNotebook() => Notebook(
      PageStore(Directory('${root.path}/pages')),
      buildModules(),
      saveDelay: const Duration(minutes: 10),
      bindersFile: File('${root.path}/app/binders.json'),
      recoveryDirectory: Directory('${root.path}/recovery'),
      folderCheckInterval: Duration.zero,
      watchFiles: false,
      backoffFirst: const Duration(milliseconds: 100),
      backoffMax: const Duration(milliseconds: 200),
    );

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_draft_commit');
      await Directory('${root.path}/pages').create();
      folder = await Directory('${root.path}/Work').create();
      away = Directory('${root.path}/Work-away');
      nb = makeNotebook();
      await nb.load();
      final s = await nb.addBinder(folder.path);
      pageId = await nb.createPage(binderPath: s.path);
      await nb.open(pageId);
      await nb.flush();
    });

    tearDown(() async {
      nb.syncHook = null;
      await nb.flush();
      nb.dispose();
      await deleteTestFolder(root);
    });

    Future<void> landed(_Draft d) => realIoUntil(() {
      try {
        return d.kept(readPage(File('${folder.path}/$pageId.canvas').readAsStringSync()));
      } on FileSystemException {
        return false; // mid-replace
      }
    }, 'the kept draft to land');

    test('the binder folder disappears with a draft open: the draft is written or kept', () async {
      final d = await _Draft.open(nb);
      folder.renameSync(away.path);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries;
      final onDisk = File('${away.path}/$pageId.canvas');
      final saved = onDisk.existsSync() && d.kept(readPage(onDisk.readAsStringSync()));
      expect(saved || kept.any((e) => e.pageId == pageId && d.kept(e.page)), isTrue);
      expect(nb.tree.roots.where((n) => n.id == pageId), isEmpty, reason: 'no ghost row at the top level');
      away.renameSync(folder.path);
    });

    test('the binder is held (another binder file) with a draft open: the draft is kept', () async {
      final d = await _Draft.open(nb);
      binderFile().writeAsStringSync(binderOther.write());
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.hold, BinderHold.otherBinder);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == pageId);
      expect(d.kept(kept.single.page), isTrue);
    });

    test('reload equivalence at a hold: restart before access returns, the replayed page equals the live one', () async {
      final original = binderFile().readAsStringSync();
      final d = await _Draft.open(nb);
      binderFile().writeAsStringSync(binderOther.write());
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.hold, BinderHold.otherBinder);
      final live = writePage(nb.current!.page);
      nb.dispose();
      nb = makeNotebook(); // a restart before access returns
      await nb.load();
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      await nb.flush();
      await landed(d);
      await nb.open(pageId);
      expect(writePage(nb.current!.page), live, reason: 'the replayed page equals the pre-restart page');
    });

    // A guard: the folder-loss path was already equivalent when this was written.
    test('reload equivalence at a folder loss (guard): restart before access returns, the replayed page equals the live one', () async {
      final d = await _Draft.open(nb);
      folder.renameSync(away.path);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue);
      final live = writePage(nb.current!.page);
      nb.dispose();
      nb = makeNotebook(); // a restart before access returns
      await nb.load();
      away.renameSync(folder.path);
      await nb.checkFolders();
      await nb.flush();
      await landed(d);
      await nb.open(pageId);
      expect(writePage(nb.current!.page), live, reason: 'the replayed page equals the pre-restart page');
    });
  });

  group('iCloud root', () {
    late ic.IcloudWorld w;
    setUp(() async {
      w = ic.IcloudWorld();
      await w.init();
    });
    tearDown(() => w.dispose());

    test('access lost with a draft open: read-only, the draft kept; writable again, and Undo undoes the draft', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final nb = w.notebook(f, pages: home);
      await nb.load();
      // The open page lives in a folder inside the iCloud root.
      final extra = await Directory(w.path('extra')).create();
      final store = PageStore(extra);
      await store.saveNew(NotedPage.create(PageMeta.create(id: 'q1', title: 'Q', order: 5)));
      await nb.addStandaloneFolder(extra.path);
      await nb.open('q1');
      final d = await _Draft.open(nb);
      f.onRootWritable!(w.drive.path, false);
      expect(nb.current!.readOnly, isTrue, reason: '_syncReadOnly runs when the root is marked');
      expect(d.inPage(), isTrue);
      await nb.flush();
      f.onRootWritable!(w.drive.path, true);
      expect(nb.current!.readOnly, isFalse, reason: 'the root passed its self-test again');
      expect(nb.readOnlyReason, isNull);
      await nb.flush();
      final onDisk = readPage(File(store.pathFor('q1')).readAsStringSync());
      final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == 'q1');
      expect(d.kept(onDisk) || kept.any((e) => d.kept(e.page)), isTrue);
      nb.current!.undo();
      expect(d.inPage(), isFalse, reason: 'Undo undoes the committed draft step');
    });

    test('a root that does not hold the open page: its draft is not committed', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final nb = w.notebook(f, pages: home); // the default folder is never untested
      await nb.load();
      final d = await _Draft.open(nb);
      f.onRootWritable!(w.drive.path, false);
      expect(d.committed, isFalse);
      expect(nb.current!.readOnly, isFalse);
    });

    // Fails without d60ededb's counting: a page already read-only for the
    // iCloud root does not count the folder loss's freeze, so the root's return
    // makes it writable while the recovery write is held.
    test('a folder loss on a page the iCloud root froze: the root returning during the held recovery write leaves it read-only', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final nb = w.notebook(f, pages: home);
      await nb.load();
      final extra = await Directory(w.path('extra')).create();
      final store = PageStore(extra);
      await store.saveNew(NotedPage.create(PageMeta.create(id: 'q1', title: 'Q', order: 5)));
      await nb.addStandaloneFolder(extra.path);
      await nb.open('q1');
      await _Draft.open(nb);
      f.onRootWritable!(w.drive.path, false); // the root freezes the page
      expect(nb.current!.readOnly, isTrue);
      final seen = <bool>[];
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point != 'write') return;
        seen.add(nb.current!.readOnly); // the folder loss's freeze, before the root returns
        f.onRootWritable!(w.drive.path, true); // runs _syncReadOnly
        seen.add(nb.current!.readOnly);
      };
      final away = Directory(w.path('extra-away'));
      extra.renameSync(away.path);
      await nb.checkFolders();
      expect(seen, isNotEmpty, reason: 'the recovery write ran');
      expect(seen, everyElement(isTrue), reason: 'read-only before and after the root returned');
      away.renameSync(extra.path);
    });

    test('another root event during the first await of a folder loss leaves the page read-only', () async {
      final f = await w.picked();
      final home = await Directory(w.path('home')).create();
      final nb = w.notebook(f, pages: home);
      await nb.load();
      await _Draft.open(nb);
      final seen = <bool>[];
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point != 'write') return;
        f.onRootWritable!('${w.root.path}/elsewhere', false); // runs _syncReadOnly
        seen.add(nb.current!.readOnly);
      };
      final away = Directory('${w.root.path}/home-away');
      home.renameSync(away.path);
      await nb.checkFolders();
      expect(seen, isNotEmpty, reason: 'the flush kept the committed draft');
      expect(seen, everyElement(isTrue));
      away.renameSync(home.path);
    });
  });
}
