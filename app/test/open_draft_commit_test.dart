// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// R-2 (review 2026-12-17 run-diff): a draft an inline editor holds (a flow
// cell, registered with `addEditorCommit`) is committed while the open page
// is still writable, before a path that ends write access saves, keeps or
// forgets the page. The draft here is a fake editor commit that adds a box,
// which is what the flow commit does to the page record.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/icloud_world.dart' as ic;
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';

/// An open editor's draft: [commit] puts one box in the page, once.
class _Draft {
  _Draft(this.nb) {
    final c = nb.current!;
    c.addEditorCommit(() {
      if (box != null) return;
      box = c.createBoxAt(const Bounds(333, 333, 0, 0));
    });
  }
  final Notebook nb;
  BoxRecord? box;
  bool get committed => box != null;
  bool inPage() => box != null && nb.current!.page.node(box!.id) != null;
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
      await nb.flush();
      final rowsBefore = _rows(nb);
      final d = _Draft(nb);
      final away = Directory('${w.root.path}/away');
      w.pages.renameSync(away.path);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue, reason: 'the draft was committed before the page turned read-only');
      final kept = (await nb.pendingRecovery()).entries;
      expect(kept.map((e) => e.pageId), [id]);
      expect(kept.single.page.node(d.box!.id), isNotNull);
      expect(_rows(nb).toSet().difference(rowsBefore.toSet()), isEmpty, reason: 'no ghost row in the tree');
      away.renameSync(w.pages.path);
    });

    test('the open file is replaced by an unreadable one: the draft is in the _blockKeep entry', () async {
      final nb = w.make();
      await nb.load();
      final id = nb.currentId!;
      await nb.flush();
      final d = _Draft(nb);
      w.pageFile(id).writeAsStringSync('{ not json');
      await nb.checkFile(w.pageFile(id).path);
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries;
      expect(kept.single.pageId, id);
      expect(kept.single.page.node(d.box!.id), isNotNull);
      expect(nb.readOnlyReason, contains('kept in recovery'));
    });

    test('the controller is already read-only during the first await of a folder loss', () async {
      final nb = w.make();
      await nb.load();
      await nb.flush();
      _Draft(nb);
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
      await nb.flush();
      _Draft(nb);
      final seen = <bool>[];
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'write') seen.add(nb.current!.readOnly);
      };
      w.pageFile(id).writeAsStringSync('{ not json');
      await nb.checkFile(w.pageFile(id).path);
      expect(seen, isNotEmpty);
      expect(seen, everyElement(isTrue));
    });

    test('Discard succeeds: the draft is discarded and nothing is saved past the floor (guard)', () async {
      final nb = w.make();
      final id = await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final d = _Draft(nb);
      w.storeFor(w.pages).failWith = null;
      await nb.discardChanges();
      expect(nb.currentId, id);
      expect(d.committed, isTrue, reason: 'committed before the floor');
      expect(nb.current!.page.nodes, isEmpty);
      expect(boxCount(readPage(w.pageFile(id).readAsStringSync())), 0);
      expect(w.recFiles(), isEmpty);
    });

    test('Discard fails: the draft is kept in the page and saved with it', () async {
      final nb = w.make();
      await w.editedPage(nb);
      w.storeFor(w.pages).failWith = accessDenied();
      await nb.flush();
      final d = _Draft(nb);
      nb.recoveryStoreForTest!.hook = (point) async {
        if (point == 'delete') throw accessDenied();
      };
      await expectLater(nb.discardChanges(), throwsA(isA<NotebookException>()));
      expect(d.inPage(), isTrue, reason: 'the draft is part of the page again');
      nb.recoveryStoreForTest!.hook = null;
      await nb.flush();
      final held = (await nb.pendingRecovery()).entries.single;
      expect(held.page.node(d.box!.id), isNotNull);
    });
  });

  group('binders', () {
    late Directory root;
    late Directory folder;
    late Directory away;
    late Notebook nb;
    late String pageId;

    File binderFile() => File('${folder.path}/$binderFileName');

    setUp(() async {
      root = await Directory.systemTemp.createTemp('noted_draft_commit');
      await Directory('${root.path}/pages').create();
      folder = await Directory('${root.path}/Work').create();
      away = Directory('${root.path}/Work-away');
      nb = Notebook(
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

    test('the binder folder disappears with a draft open: the draft is written or kept', () async {
      final d = _Draft(nb);
      folder.renameSync(away.path);
      await nb.checkFolders();
      expect(nb.current!.readOnly, isTrue);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries;
      final onDisk = File('${away.path}/$pageId.canvas');
      final saved = onDisk.existsSync() && readPage(onDisk.readAsStringSync()).node(d.box?.id ?? '') != null;
      expect(saved || kept.any((e) => e.pageId == pageId && e.page.node(d.box!.id) != null), isTrue);
      expect(nb.tree.roots.where((n) => n.id == pageId), isEmpty, reason: 'no ghost row at the top level');
      away.renameSync(folder.path);
    });

    test('the binder is held (another binder file) with a draft open: the draft is kept', () async {
      final d = _Draft(nb);
      binderFile().writeAsStringSync(binderOther.write());
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.hold, BinderHold.otherBinder);
      expect(d.inPage(), isTrue);
      final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == pageId);
      expect(kept.single.page.node(d.box!.id), isNotNull);
    });
    test('reload equivalence: a draft committed at a hold survives a restart and lands when the binder is back', () async {
      final original = binderFile().readAsStringSync();
      final d = _Draft(nb);
      binderFile().writeAsStringSync(binderOther.write());
      await nb.checkBinderFile(binderFile().path);
      expect(nb.binders.single.hold, BinderHold.otherBinder);
      final live = writePage(nb.current!.page);
      nb.dispose();
      // A restart before access returns.
      nb = Notebook(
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
      await nb.load();
      binderFile().writeAsStringSync(original);
      await nb.checkBinderFile(binderFile().path);
      await nb.flush();
      final file = File('${folder.path}/$pageId.canvas');
      await realIoUntil(() {
        try {
          return readPage(file.readAsStringSync()).node(d.box!.id) != null;
        } on FileSystemException {
          return false; // mid-replace
        }
      }, 'the kept draft to land');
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

    test('access lost with a draft open: the page turns read-only and the draft is kept', () async {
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
      final id = 'q1';
      final d = _Draft(nb);
      f.onRootWritable!(w.drive.path, false);
      expect(nb.current!.readOnly, isTrue, reason: '_syncReadOnly runs when the root is marked');
      expect(d.inPage(), isTrue);
      await nb.flush();
      f.onRootWritable!(w.drive.path, true);
      await nb.flush();
      final onDisk = readPage(File(store.pathFor(id)).readAsStringSync());
      final kept = (await nb.pendingRecovery()).entries.where((e) => e.pageId == id);
      expect(onDisk.node(d.box!.id) != null || kept.any((e) => e.page.node(d.box!.id) != null), isTrue);
    });
  });
}
