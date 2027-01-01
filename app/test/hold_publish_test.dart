// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A conflict-copy merge into a closed page that is already waiting for the
// folder lock when a delete of the page starts must not publish (0143, 0216,
// run 2026-12-03 R-1): the hold is checked again inside the locked turn.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/gate_store.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';

const _doc = 'MARK_P_pre_delete';

Map<String, Object?> _body(String text) => {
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
  final sep = Platform.pathSeparator;
  late Directory root;
  late Directory dir;
  late Directory app;
  late ModuleRegistry modules;
  late Notebook nb;
  late GateStore store;
  Future<void> Function(String, String)? hook;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_holdpub');
    dir = await Directory('${root.path}${sep}pages').create();
    app = await Directory('${root.path}${sep}app').create();
    modules = buildModules();
    hook = null;
    nb = Notebook(
      store = GateStore(Directory(dir.path)),
      modules,
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: Directory('${root.path}${sep}rec'),
      bindersFile: File('${app.path}${sep}binders.json'),
      folderCheckInterval: Duration.zero,
    );
    nb.syncHook = (point, path) async => hook?.call(point, path);
  });

  tearDown(() async {
    if (!nb.disposedForTest) nb.dispose();
    await deleteTestFolder(root);
  });

  NotedPage withBox(NotedPage base, String text, double y) {
    final codec = modules.codecs.codecFor('noted.note')!;
    final b = commitBox(
      createBox(codec, Bounds(10, y, 200, 40)),
      codec,
      codec.decode(_body(text), 1),
    );
    return base.insertNode(b);
  }

  // Checks the folders until page [id] is listed again, or the limit passes.
  Future<void> checkedUntilListed(String id) async {
    final end = DateTime.now().add(const Duration(seconds: 15) * realIoScale);
    while (nb.tree[id] == null && DateTime.now().isBefore(end)) {
      await nb.checkFolders();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a delete that starts while the copy merge waits for the folder lock: nothing is published, the copy stays; after the hold it is merged', () async {
    await nb.load();
    final p = nb.currentId!;
    final c0 = nb.current!;
    final box = c0.createBoxAt(const Bounds(10, 10, 0, 0));
    c0.commit(box.id, modules.codecs.codecFor('noted.note')!.decode(_body(_doc), 1));
    await nb.flush();
    final pText = File('${dir.path}$sep$p.canvas').readAsStringSync();
    await nb.createPage(); // another page stays open
    await nb.flush();

    // A: another file of P's id (not registered), and its conflict copy.
    final meta = readPage(pText).meta;
    final aText = writePage(withBox(NotedPage.create(meta), 'MARK_A', 100));
    final cText = writePage(withBox(NotedPage.create(meta), 'MARK_C', 200));
    final a = '${dir.path}${sep}dupB.canvas';
    final c = '${dir.path}${sep}dupB-HOST.canvas';
    File(a).writeAsStringSync(aText);
    File(c).writeAsStringSync(cText);

    final gate = Completer<void>();
    Future<void>? holding;
    Future<DeletedPages>? deleting;
    var fired = false;
    hook = (point, path) async {
      if (point != 'original-read' || fired) return;
      fired = true;
      hook = null;
      // The merge's own check passes right after this hook; then it queues for
      // the folder lock behind this job. The delete starts after that.
      holding = nb.folderLocks.run(Directory(dir.path), () => gate.future);
      Timer.run(() {
        deleting = nb.delete(p);
        addTearDown(() async {
          try {
            await deleting!.timeout(const Duration(seconds: 30));
          } on Object {
            // the failure already reported is the one that matters
          }
        });
        () async {
          for (var i = 0; i < 2000 && !nb.deleteHoldsForTest(p); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          gate.complete();
        }();
      });
    };
    await nb.checkFile(c);
    await holding;
    final d = await deleting!;
    expect(fired, isTrue);
    expect(nb.deleteHoldsForTest(p), isTrue);

    expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
    expect(File(c).readAsStringSync(), cText, reason: 'the copy stays');
    expect(nb.tree[p], isNull, reason: 'P is deleted, A is not registered');

    // Let go of the delete: the copy is merged into A as the held route does.
    nb.discardDeleted(d);
    await checkedUntilListed(p);
    expect(nb.tree[p], isNotNull, reason: 'A listed as P');
    await nb.checkFolders();
    await nb.flush();
    expect(File(c).existsSync(), isFalse, reason: 'the copy is merged into A');
    final merged = File(a).readAsStringSync();
    expect(merged, contains('MARK_A'));
    expect(merged, contains('MARK_C'));
  });

  // The open page is shown from its conflict-copy-named file B, and the
  // original A arrives with something the screen lacks; the merge of A into the
  // screen is checkFile(B). A delete of the page starts [early] (before the
  // merge's last check) or while the write waits for the folder lock.
  for (final early in [false, true]) {
    test('open page, own-copy merge, a delete that starts ${early ? 'before the last check' : 'while the write waits for the folder lock'}: the original is not written', () async {
      const id = 'p1';
      final b = '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas';
      final a = '${dir.path}$sep$id.canvas';
      final base = NotedPage.create(
        PageMeta.create(id: id, title: 'Page', order: 0),
      );
      File(b).writeAsStringSync(writePage(withBox(base, 'MARK_BASE', 10)));
      await nb.load();
      if (nb.currentId != id) await nb.open(id);
      expect(nb.pageFileForTest(id), b);
      final aText = writePage(withBox(readPage(File(b).readAsStringSync()), 'MARK_A', 400));
      File(a).writeAsStringSync(aText);
      final c = nb.current!;
      final e = c.createBoxAt(const Bounds(10, 300, 0, 0));
      c.commit(e.id, modules.codecs.codecFor('noted.note')!.decode(_body('MARK_E'), 1));

      final gate = Completer<void>();
      Future<void>? holding;
      Future<DeletedPages>? deleting;
      var fired = false;
      Future<void> startDelete() async {
        deleting = Zone.root.run(() => nb.delete(id)); // outside the save-chain job zone
        addTearDown(() async {
          try {
            await deleting!.timeout(const Duration(seconds: 30));
          } on Object {
            // the failure already reported is the one that matters
          }
        });
        for (var i = 0; i < 2000 && !nb.deleteHoldsForTest(id); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }

      hook = (point, path) async {
        if (point != 'own-copy-merged' || fired) return;
        fired = true;
        hook = null;
        if (early) {
          await startDelete();
        } else {
          holding = nb.folderLocks.run(Directory(dir.path), () => gate.future);
          Timer.run(() => startDelete().whenComplete(gate.complete));
        }
      };
      await nb.checkFile(b).timeout(const Duration(seconds: 30));
      await holding;
      expect(fired, isTrue);
      expect(nb.deleteHoldsForTest(id), isTrue);
      expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
      await deleting;
    });
  }

  // No leftover of a replace: no temp, no set-aside or verified file.
  List<String> leftovers() => [
    for (final e in dir.listSync())
      if (e.path.endsWith('.tmp') || e.path.endsWith(asideSuffix) || e.path.endsWith(verifiedSuffix)) e.path,
  ];

  // The window the in-lock check can't see: the delete's hold begins after it,
  // while the page store prepares the publish (the temp file is written, the
  // platform coordinator is asked), without the folder lock. [GateStore] runs
  // [beforeReplaceOnce] at that point; the publish's own last check must refuse.
  Future<void> hold(String id, void Function(Future<DeletedPages>) started) async {
    final d = Zone.root.run(() => nb.delete(id)); // outside the save-chain job zone
    started(d);
    addTearDown(() async {
      try {
        await d.timeout(const Duration(seconds: 30));
      } on Object {
        // the failure already reported is the one that matters
      }
    });
    for (var i = 0; i < 2000 && !nb.deleteHoldsForTest(id); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('a delete whose hold begins inside the publish window of a closed copy merge: A is not written, the copy stays, no leftovers; after the hold the copy is merged', () async {
    await nb.load();
    final p = nb.currentId!;
    final c0 = nb.current!;
    final box = c0.createBoxAt(const Bounds(10, 10, 0, 0));
    c0.commit(box.id, modules.codecs.codecFor('noted.note')!.decode(_body(_doc), 1));
    await nb.flush();
    final meta = readPage(File('${dir.path}$sep$p.canvas').readAsStringSync()).meta;
    await nb.createPage(); // another page stays open
    await nb.flush();
    final aText = writePage(withBox(NotedPage.create(meta), 'MARK_A', 100));
    final cText = writePage(withBox(NotedPage.create(meta), 'MARK_C', 200));
    final a = '${dir.path}${sep}dupB.canvas';
    final c = '${dir.path}${sep}dupB-HOST.canvas';
    File(a).writeAsStringSync(aText);
    File(c).writeAsStringSync(cText);

    Future<DeletedPages>? deleting;
    var fired = false;
    store.beforeReplaceOnce = () async {
      fired = true;
      await hold(p, (d) => deleting = d);
    };
    await nb.checkFile(c).timeout(const Duration(seconds: 30));
    expect(fired, isTrue);
    expect(nb.deleteHoldsForTest(p), isTrue);
    final d = await deleting!;
    expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
    expect(File(c).readAsStringSync(), cText, reason: 'the copy stays');
    expect(nb.tree[p], isNull);
    expect(leftovers(), isEmpty);

    nb.discardDeleted(d);
    await checkedUntilListed(p);
    expect(nb.tree[p], isNotNull, reason: 'A listed as P');
    await nb.checkFolders();
    await nb.flush();
    expect(File(c).existsSync(), isFalse, reason: 'the copy is merged into A');
    expect(File(a).readAsStringSync(), contains('MARK_C'));
  });

  test('open page, own-copy merge, a delete whose hold begins inside the publish window: the original is not written, no leftovers', () async {
    const id = 'p1';
    final b = '${dir.path}$sep$id-NOTED-MCP-0123456789abcdef.canvas';
    final a = '${dir.path}$sep$id.canvas';
    final base = NotedPage.create(PageMeta.create(id: id, title: 'Page', order: 0));
    File(b).writeAsStringSync(writePage(withBox(base, 'MARK_BASE', 10)));
    await nb.load();
    if (nb.currentId != id) await nb.open(id);
    expect(nb.pageFileForTest(id), b);
    final aText = writePage(withBox(readPage(File(b).readAsStringSync()), 'MARK_A', 400));
    File(a).writeAsStringSync(aText);
    final c = nb.current!;
    final e = c.createBoxAt(const Bounds(10, 300, 0, 0));
    c.commit(e.id, modules.codecs.codecFor('noted.note')!.decode(_body('MARK_E'), 1));

    Future<DeletedPages>? deleting;
    var fired = false;
    store.beforeReplaceOnce = () async {
      fired = true;
      await hold(id, (d) => deleting = d);
    };
    await nb.checkFile(b).timeout(const Duration(seconds: 30));
    expect(fired, isTrue);
    expect(nb.deleteHoldsForTest(id), isTrue);
    expect(File(a).readAsStringSync(), aText, reason: 'A is byte-identical');
    await deleting;
    expect(File(a).readAsStringSync(), aText);
    expect(leftovers(), isEmpty);
  });
}
